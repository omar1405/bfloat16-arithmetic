"""Integer reference model for the parameterized binary floating-point blocks."""

from dataclasses import dataclass

INVALID, OVERFLOW, UNDERFLOW, INEXACT = 8, 4, 2, 1


@dataclass(frozen=True)
class Format:
    exp_width: int
    frac_width: int

    @property
    def bias(self):
        return (1 << (self.exp_width - 1)) - 1

    @property
    def max_exp_code(self):
        return (1 << self.exp_width) - 1

    @property
    def sign_position(self):
        return self.exp_width + self.frac_width

    @property
    def quiet_nan(self):
        return self.infinity(0) | (1 << (self.frac_width - 1))

    def infinity(self, sign):
        return (sign << self.sign_position) | (self.max_exp_code << self.frac_width)

    def decode(self, bits):
        sign = bits >> self.sign_position
        exponent = (bits >> self.frac_width) & self.max_exp_code
        fraction = bits & ((1 << self.frac_width) - 1)
        if exponent == self.max_exp_code:
            if fraction == 0:
                return "inf", sign, 0, 0
            return ("qnan" if fraction >> (self.frac_width - 1) else "snan"), sign, 0, 0
        if exponent:
            fraction |= 1 << self.frac_width
        return "finite", sign, fraction, max(exponent, 1) - self.bias - self.frac_width

    def encode(self, sign, magnitude, scale):
        """Round the exact nonnegative integer magnitude times 2**scale."""
        sign_bits = sign << self.sign_position
        if magnitude == 0:
            return sign_bits, 0

        exponent = magnitude.bit_length() - 1 + scale
        min_exponent = 1 - self.bias
        exponent = max(min_exponent, exponent)
        cut = exponent - self.frac_width - scale
        if cut > 0:
            denominator = 1 << cut
            rounded, remainder = divmod(magnitude, denominator)
            twice_remainder = remainder * 2
            rounded += twice_remainder > denominator or (
                twice_remainder == denominator and rounded % 2
            )
        else:
            rounded, remainder = magnitude << -cut, 0

        hidden_bit = 1 << self.frac_width
        if rounded == 2 * hidden_bit:
            rounded >>= 1
            exponent += 1
        if exponent > self.bias:
            return self.infinity(sign), OVERFLOW | INEXACT
        if rounded < hidden_bit:
            return sign_bits | rounded, (UNDERFLOW | INEXACT) if remainder else 0
        return sign_bits | ((exponent + self.bias) << self.frac_width) | (rounded - hidden_bit), (
            INEXACT if remainder else 0
        )


BF16 = Format(8, 7)
FP32 = Format(8, 23)


def convert(bits, source, destination):
    kind, sign, magnitude, scale = source.decode(bits)
    if kind == "inf":
        return destination.infinity(sign), 0
    if kind != "finite":
        return destination.quiet_nan, INVALID if kind == "snan" else 0
    return destination.encode(sign, magnitude, scale)


def multiply(a, b, source, destination):
    kind_a, sign_a, mag_a, scale_a = source.decode(a)
    kind_b, sign_b, mag_b, scale_b = source.decode(b)
    result_sign = sign_a ^ sign_b
    invalid = "snan" in (kind_a, kind_b) or (
        kind_a == "inf" and kind_b == "finite" and mag_b == 0
    ) or (
        kind_b == "inf" and kind_a == "finite" and mag_a == 0
    )
    if invalid or "qnan" in (kind_a, kind_b):
        return destination.quiet_nan, INVALID if invalid else 0
    if "inf" in (kind_a, kind_b):
        return destination.infinity(result_sign), 0
    return destination.encode(result_sign, mag_a * mag_b, scale_a + scale_b)


def add(a, b, fmt):
    kind_a, sign_a, mag_a, scale_a = fmt.decode(a)
    kind_b, sign_b, mag_b, scale_b = fmt.decode(b)
    invalid = "snan" in (kind_a, kind_b) or (kind_a == kind_b == "inf" and sign_a != sign_b)
    if invalid or "qnan" in (kind_a, kind_b):
        return fmt.quiet_nan, INVALID if invalid else 0
    if kind_a == "inf":
        return fmt.infinity(sign_a), 0
    if kind_b == "inf":
        return fmt.infinity(sign_b), 0

    common_scale = min(scale_a, scale_b)
    lhs = (-mag_a if sign_a else mag_a) << (scale_a - common_scale)
    rhs = (-mag_b if sign_b else mag_b) << (scale_b - common_scale)
    total = lhs + rhs
    negative_zero = total == 0 and sign_a == sign_b == 1
    return fmt.encode(int(total < 0 or negative_zero), abs(total), common_scale)


def fma(a, b, c, fmt):
    """a * b + c with one rounding."""
    kind_a, sign_a, mag_a, scale_a = fmt.decode(a)
    kind_b, sign_b, mag_b, scale_b = fmt.decode(b)
    kind_c, sign_c, mag_c, scale_c = fmt.decode(c)
    product_sign = sign_a ^ sign_b
    product_inf = "inf" in (kind_a, kind_b)
    kinds = (kind_a, kind_b, kind_c)
    invalid = "snan" in kinds or (
        kind_a == "inf" and kind_b == "finite" and mag_b == 0
    ) or (
        kind_b == "inf" and kind_a == "finite" and mag_a == 0
    ) or (
        product_inf and "nan" not in kind_a + kind_b
        and kind_c == "inf" and sign_c != product_sign
    )
    if invalid or "qnan" in kinds:
        return fmt.quiet_nan, INVALID if invalid else 0
    if product_inf:
        return fmt.infinity(product_sign), 0
    if kind_c == "inf":
        return fmt.infinity(sign_c), 0

    common_scale = min(scale_a + scale_b, scale_c)
    product = (mag_a * mag_b) << (scale_a + scale_b - common_scale)
    addend = mag_c << (scale_c - common_scale)
    total = (-product if product_sign else product) + (-addend if sign_c else addend)
    if total == 0:
        return fmt.encode(product_sign if product_sign == sign_c else 0, 0, common_scale)
    return fmt.encode(int(total < 0), abs(total), common_scale)


LESS, EQUAL, GREATER, UNORDERED = 1, 2, 4, 8


def compare(a, b, fmt, signaling=False):
    """Relation of a to b as one of LESS, EQUAL, GREATER, UNORDERED.

    A quiet comparison raises invalid for a signaling NaN only. A signaling
    comparison raises it for any NaN.
    """
    kind_a, sign_a, mag_a, scale_a = fmt.decode(a)
    kind_b, sign_b, mag_b, scale_b = fmt.decode(b)
    kinds = (kind_a, kind_b)
    if "snan" in kinds or "qnan" in kinds:
        return UNORDERED, INVALID if signaling or "snan" in kinds else 0

    def key(kind, sign, magnitude, scale):
        if kind == "inf":
            return (-1) ** sign * 2, 0
        common = min(scale_a, scale_b)
        return 0, (-1) ** sign * (magnitude << (scale - common))

    left, right = key(kind_a, sign_a, mag_a, scale_a), key(kind_b, sign_b, mag_b, scale_b)
    return (LESS if left < right else GREATER if left > right else EQUAL), 0


CLASSES = ("negative infinity", "negative normal", "negative subnormal", "negative zero",
           "positive zero", "positive subnormal", "positive normal", "positive infinity",
           "signaling NaN", "quiet NaN")


def classify(a, fmt):
    """One-hot class of a; bit i stands for CLASSES[i]."""
    kind, sign, magnitude, _ = fmt.decode(a)
    if kind == "snan":
        return 1 << 8
    if kind == "qnan":
        return 1 << 9
    if kind == "inf":
        rank = 0
    elif magnitude == 0:
        rank = 3
    elif magnitude >> fmt.frac_width:
        rank = 1
    else:
        rank = 2
    return 1 << (7 - rank if sign == 0 else rank)


def to_int(a, fmt, width, toward_zero=False):
    """Float to signed two's-complement integer of `width` bits.

    Rounds to nearest, ties to even, or toward zero. A NaN, an infinity or a
    value out of range raises invalid and returns the nearest limit; a NaN
    returns the largest integer.
    """
    kind, sign, magnitude, scale = fmt.decode(a)
    mask = (1 << width) - 1
    largest, smallest = (1 << (width - 1)) - 1, -(1 << (width - 1))
    if kind != "finite":
        return (smallest if kind == "inf" and sign else largest) & mask, INVALID
    if scale >= 0:
        rounded, remainder = magnitude << scale, 0
    else:
        denominator = 1 << -scale
        rounded, remainder = divmod(magnitude, denominator)
        if not toward_zero:
            rounded += 2 * remainder > denominator or (2 * remainder == denominator and rounded % 2)
    value = -rounded if sign else rounded
    if value > largest or value < smallest:
        return (smallest if sign else largest) & mask, INVALID
    return value & mask, INEXACT if remainder else 0


def from_int(bits, width, fmt):
    """Signed two's-complement integer of `width` bits to float."""
    value = bits - (1 << width) if bits >> (width - 1) else bits
    return fmt.encode(int(value < 0), abs(value), 0)
