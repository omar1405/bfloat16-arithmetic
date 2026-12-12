"""Directed flag checks and an independent NumPy cross-check for data bits."""

import unittest

import numpy as np

from fractions import Fraction

from fpref import (BF16, EQUAL, FP32, GREATER, INEXACT, INVALID, LESS, OVERFLOW, UNDERFLOW, UNORDERED,
                   add, classify, compare, convert, fma, from_int, multiply, to_int)


class TestReference(unittest.TestCase):
    def test_signed_zero(self):
        self.assertEqual(add(0x80000000, 0, FP32), (0, 0))
        self.assertEqual(add(0x80000000, 0x80000000, FP32), (0x80000000, 0))
        self.assertEqual(add(0x3F800000, 0xBF800000, FP32), (0, 0))
        self.assertEqual(multiply(0x8000, 0x3F80, BF16, FP32), (0x80000000, 0))

    def test_canonical_nan_and_invalid(self):
        self.assertEqual(add(0x7FC00001, 0, FP32), (0x7FC00000, 0))
        self.assertEqual(add(0x7F800001, 0, FP32), (0x7FC00000, INVALID))
        self.assertEqual(add(0x7F800000, 0xFF800000, FP32), (0x7FC00000, INVALID))
        self.assertEqual(multiply(0x7F80, 0, BF16, FP32), (0x7FC00000, INVALID))

    def test_underflow_overflow_and_ties(self):
        self.assertEqual(convert(0x3F808000, FP32, BF16), (0x3F80, INEXACT))
        self.assertEqual(convert(0x3F818000, FP32, BF16), (0x3F82, INEXACT))
        self.assertEqual(convert(0x00010000, FP32, BF16), (1, 0))
        self.assertEqual(convert(0x00008000, FP32, BF16), (0, UNDERFLOW | INEXACT))
        self.assertEqual(convert(0x007F8000, FP32, BF16), (0x0080, INEXACT))
        self.assertEqual(convert(0x7F7F8000, FP32, BF16), (0x7F80, OVERFLOW | INEXACT))
        self.assertEqual(multiply(0x0001, 0x3780, BF16, FP32), (1, 0))
        self.assertEqual(multiply(0x0001, 0x3700, BF16, FP32), (0, UNDERFLOW | INEXACT))

    def test_fp32_random_against_numpy(self):
        rng = np.random.default_rng(9142026)
        a = rng.integers(0, 2**32, 50_000, dtype=np.uint32)
        b = rng.integers(0, 2**32, 50_000, dtype=np.uint32)
        for model, op in ((lambda x, y: add(x, y, FP32), np.add),
                          (lambda x, y: multiply(x, y, FP32, FP32), np.multiply)):
            with np.errstate(invalid="ignore", under="ignore", over="ignore"):
                values = op(a.view(np.float32), b.view(np.float32))
            expected = values.view(np.uint32).copy()
            expected[np.isnan(values)] = FP32.quiet_nan
            result = np.fromiter((model(int(x), int(y))[0] for x, y in zip(a, b)), dtype=np.uint32)
            np.testing.assert_array_equal(result, expected)

    def test_fma_special_cases(self):
        one, two, three = 0x3F800000, 0x40000000, 0x40400000
        self.assertEqual(fma(two, three, one, FP32), (0x40E00000, 0))                  # 2 * 3 + 1 = 7
        self.assertEqual(fma(one, one, 0xBF800000, FP32), (0, 0))                      # exact cancellation
        self.assertEqual(fma(0x80000000, one, 0x80000000, FP32), (0x80000000, 0))      # -0 * 1 + -0
        self.assertEqual(fma(0x7F800000, 0, 0x7FC00000, FP32), (0x7FC00000, INVALID))  # inf * 0 + qNaN
        self.assertEqual(fma(0x7F800000, one, 0xFF800000, FP32), (0x7FC00000, INVALID))
        self.assertEqual(fma(0x7F800000, one, 0x7F800000, FP32), (0x7F800000, 0))
        # (1 + 2^-12)^2 - 1 = 2^-11 + 2^-24: exact when fused; a separate multiply rounds the 2^-24 away
        x = 0x3F800800
        self.assertEqual(fma(x, x, 0xBF800000, FP32), (0x3A000400, 0))
        product, _ = multiply(x, x, FP32, FP32)
        self.assertEqual(add(product, 0xBF800000, FP32), (0x3A000000, 0))

    def test_fma_is_the_nearest_float(self):
        rng = np.random.default_rng(5152026)
        raw = rng.integers(0, 2**32, (20_000, 3), dtype=np.uint32)
        # half of the triples: c within a few binades of a * b
        ea = (raw[:, 0] >> 23) & 0xFF
        eb = (raw[:, 1] >> 23) & 0xFF
        ec = np.clip(ea.astype(np.int64) + eb - 127 + rng.integers(-3, 4, len(raw)), 1, 254)
        near = rng.random(len(raw)) < 0.5
        raw[near, 2] = (raw[near, 2] & 0x807FFFFF) | (ec[near].astype(np.uint32) << 23)
        checked = 0
        for a, b, c in raw.tolist():
            values = np.array([a, b, c], dtype=np.uint32).view(np.float32)
            if not np.all(np.isfinite(values)):
                continue
            exact = Fraction(float(values[0])) * Fraction(float(values[1])) + Fraction(float(values[2]))
            bits, _ = fma(a, b, c, FP32)
            got = np.array([bits], dtype=np.uint32).view(np.float32)[0]
            if np.isinf(got):
                self.assertGreaterEqual(abs(exact), Fraction(2) ** 128 - Fraction(2) ** 103)
                continue
            error = abs(Fraction(float(got)) - exact)
            for side in (-np.inf, np.inf):
                neighbour = np.nextafter(got, np.float32(side))
                if np.isfinite(neighbour):
                    self.assertLessEqual(error, abs(Fraction(float(neighbour)) - exact))
            checked += 1
        self.assertGreater(checked, 15_000)

    def test_compare(self):
        self.assertEqual(compare(0x80000000, 0, FP32), (EQUAL, 0))
        self.assertEqual(compare(0xFF800000, 0x7F800000, FP32), (LESS, 0))
        self.assertEqual(compare(0x7FC00000, 0, FP32), (UNORDERED, 0))
        self.assertEqual(compare(0x7FC00000, 0, FP32, signaling=True), (UNORDERED, INVALID))
        self.assertEqual(compare(0x7F800001, 0, FP32), (UNORDERED, INVALID))
        rng = np.random.default_rng(6162026)
        a = rng.integers(0, 2**32, 50_000, dtype=np.uint32)
        b = np.where(rng.random(50_000) < 0.2, a, rng.integers(0, 2**32, 50_000, dtype=np.uint32)).astype(np.uint32)
        fa, fb = a.view(np.float32), b.view(np.float32)
        with np.errstate(invalid="ignore"):
            expected = np.where(np.isnan(fa) | np.isnan(fb), UNORDERED,
                                np.where(fa < fb, LESS, np.where(fa > fb, GREATER, EQUAL)))
        result = [compare(int(x), int(y), FP32)[0] for x, y in zip(a, b)]
        np.testing.assert_array_equal(result, expected)

    def test_classify(self):
        cases = (0xFF80, 0xBF80, 0x8001, 0x8000, 0x0000, 0x007F, 0x7F7F, 0x7F80, 0x7F81, 0x7FC0)
        self.assertEqual([classify(bits, BF16) for bits in cases], [1 << i for i in range(10)])

    def test_integer_conversion(self):
        self.assertEqual(to_int(0x3FC0, BF16, 16), (2, INEXACT))                 # 1.5 -> 2 (tie to even)
        self.assertEqual(to_int(0x4020, BF16, 16), (2, INEXACT))                 # 2.5 -> 2
        self.assertEqual(to_int(0xC020, BF16, 16, toward_zero=True), (0xFFFE, INEXACT))
        self.assertEqual(to_int(0x4700, BF16, 16), (0x7FFF, INVALID))            # 32768 does not fit
        self.assertEqual(to_int(0xC700, BF16, 16), (0x8000, 0))                  # -32768 does
        self.assertEqual(to_int(0x7FC0, BF16, 16), (0x7FFF, INVALID))
        self.assertEqual(to_int(0xFF80, BF16, 16), (0x8000, INVALID))
        self.assertEqual(from_int(0xFFFF, 16, BF16), (0xBF80, 0))
        self.assertEqual(from_int(0x8000, 16, BF16), (0xC700, 0))
        self.assertEqual(from_int(0x7FFF, 16, BF16), (0x4700, INEXACT))
        rng = np.random.default_rng(7172026)
        ints = rng.integers(-2**31, 2**31, 50_000, dtype=np.int64)
        expected = ints.astype(np.float32).view(np.uint32)
        result = [from_int(int(x) & 0xFFFFFFFF, 32, FP32)[0] for x in ints]
        np.testing.assert_array_equal(np.array(result, dtype=np.uint32), expected)
        floats = (rng.random(50_000) * 2 - 1).astype(np.float32) * np.float32(2.0) ** rng.integers(-3, 31, 50_000).astype(np.float32)
        for mode, reference in ((False, np.rint), (True, np.trunc)):
            expected = reference(floats.astype(np.float64)).astype(np.int64) & 0xFFFFFFFF
            result = [to_int(int(x), FP32, 32, toward_zero=mode)[0] for x in floats.view(np.uint32)]
            np.testing.assert_array_equal(np.array(result, dtype=np.int64), expected)


if __name__ == "__main__":
    unittest.main()
