# Bfloat16 arithmetic

[![CI](https://github.com/omar1405/bfloat16-arithmetic/actions/workflows/ci.yml/badge.svg)](https://github.com/omar1405/bfloat16-arithmetic/actions/workflows/ci.yml)
![Verilog](https://img.shields.io/badge/RTL-Verilog--2005-%23257de0)
![MIT license](https://img.shields.io/badge/license-MIT-%2300b894)

Portable binary floating-point adders, multipliers, fused multiply-adders,
comparators and converters for FPGA datapaths. The arithmetic accepts one operation per clock and handles
subnormals, signed zeros, infinities and NaNs in round-to-nearest-even mode.

![Stages of the floating-point adder](docs/img/adder-stages.png)

## Operators

| RTL module | Default operation | Format parameters |
|---|---|---|
| `fp_add` | FP32 plus FP32 to FP32 | `EXP_W=8`, `FRAC_W=23` |
| `fp_mul` | BF16 times BF16 to BF16 | `EXP_W=8`, `FRAC_W=7` |
| `fp_mul_widen` | BF16 times BF16 to FP32 | `EXP_W=8`, `FRAC_W=7`, `OUT_FRAC_W=23` |
| `fp_convert` | FP32 to BF16 | `EXP_W=8`, `IN_FRAC_W=23`, `OUT_FRAC_W=7` |
| `fp_fma` | BF16 times BF16 plus BF16, one rounding | `EXP_W=8`, `FRAC_W=7` |
| `fp_compare` | Less, equal, greater or unordered | `EXP_W=8`, `FRAC_W=7`, `SIGNALING=0` |
| `fp_classify` | One-hot class of a BF16 value | `EXP_W=8`, `FRAC_W=7` |
| `fp_to_int` | BF16 to signed 16-bit integer | `EXP_W=8`, `FRAC_W=7`, `INT_W=16`, `TOWARD_ZERO=0` |
| `fp_from_int` | Signed 16-bit integer to BF16 | `EXP_W=8`, `FRAC_W=7`, `INT_W=16` |

The format is one sign bit followed by the biased exponent and the fraction,
from most to least significant. BF16 has eight exponent bits and seven stored
fraction bits. FP32 has the same exponent width and 23 stored fraction bits.
Set `IN_FRAC_W=7` and `OUT_FRAC_W=23` for BF16 expansion. Smaller formats
use the same binary encoding rules with a bias of 2^(EXP_W−1)−1.
The supported exponent width is 3–8 bits and the fraction width is 2–23 bits.

## Arithmetic

The adder compares operand magnitudes, aligns the smaller significand with
guard, round and sticky bits, then adds or subtracts according to the input
signs. The multiplier takes the integer product of the two significands.
Both operators normalize the result, shift into the subnormal range when
needed and round once at the output precision.

The default widening multiplier has an exact 8×8-bit significand product.
Gradual underflow can discard product bits when encoding the result in FP32.
Overflow returns signed infinity. The converter keeps the exponent width
fixed and rounds the encoded magnitude when narrowing.

![BF16 rounding error lies within half an ulp around unity](docs/img/bf16-rounding.png)

### Fused multiply-add

`fp_fma` computes a × b + c and rounds once. It normalizes the three
significands, so a subnormal operand costs no precision, and keeps the exact
product. The addend is shifted against the product in a frame of
3·`FRAC_W`+8 bits, and the bits it loses below the frame become one sticky
bit. When the addend lies more than a product width above the product, the
product becomes the sticky bit instead. Invert the sign of `c` for
a × b − c, or the sign of `a` for c − a × b.

For example, (1 + 2^−12)² − 1 is 2^−11 + 2^−24. `fp_fma` returns that value
exactly in FP32. A multiply followed by an add returns 2^−11, because the
product is rounded first.

### Comparison and classification

`fp_compare` sets exactly one of `result[3:0]` = {unordered, greater, equal,
less}. The two zeros are equal and any NaN operand gives unordered. With
`SIGNALING=0` only a signaling NaN raises invalid; with `SIGNALING=1` any NaN
does. `fp_classify` sets exactly one of ten bits, from bit 0 to bit 9:
negative infinity, negative normal, negative subnormal, negative zero,
positive zero, positive subnormal, positive normal, positive infinity,
signaling NaN, quiet NaN. It has no `flags` output.

### Integer conversion

`fp_to_int` returns a signed two's-complement integer of `INT_W` bits. It
rounds to nearest, ties to even, or toward zero with `TOWARD_ZERO=1`. A NaN,
an infinity or a value out of range raises invalid and returns the nearest
limit; a NaN returns the largest integer. Otherwise the only flag is
inexact. `fp_from_int` takes a signed integer on `a` and rounds it to
nearest, ties to even.

## Interface and timing

| Port | Direction | Meaning |
|---|---|---|
| `clk` | Input | Rising-edge transaction clock |
| `rst` | Input | Active-high reset clears valid state at a rising edge |
| `s_valid` | Input | Marks available operands |
| `a`, `b`, `c` | Input | Operands. `c` is the addend of `fp_fma`. One-operand blocks have only `a` |
| `m_valid` | Output | Marks a result and its flags |
| `result` | Output | Encoded floating-point result |
| `flags[3:0]` | Output | Invalid, overflow, underflow and inexact, from MSB to LSB |

`LATENCY` is 0 through 3 and defaults to 1. For `LATENCY` of at least 1, a
rising edge E0 with `s_valid=1` and `rst=0` accepts operands. A synchronous
consumer samples that result at E0+`LATENCY`. At 0, the receiver samples the
combinational result at E0 and reset masks `m_valid` immediately. An input
bubble propagates through the valid pipeline. A synchronous reset discards
pending outputs and payload is unspecified while `m_valid=0`.

The interface accepts one set of operands each clock. It has no output
backpressure, so the receiving logic must consume each valid result.
Addition places an alignment register at latency 2 and an arithmetic
register at latency 3. Multiplication registers the product at latency 2
and adds an input register at latency 3. Extra conversion latency delays
the rounded result. The fused multiply-add registers the product and the
aligned addend at latency 2 and the sum at latency 3. Comparison,
classification and integer conversion delay their result.

A NaN becomes a positive canonical quiet NaN. A signaling NaN, opposite
infinities added together or zero times infinity raises invalid. In `fp_fma`,
zero times infinity raises invalid even when `c` is a quiet NaN. Tininess is
detected after rounding. An exact subnormal does not raise underflow.
Exact cancellation returns positive zero unless both input zeros are negative.

## PPA

The configuration list covers BF16 and FP32 arithmetic at different pipeline
depths, plus the widening product and narrowing converter. The commercial
flow table below is populated from implementation reports.

<!-- PPA-TABLE:BEGIN -->
| Config | Parameters | LUT | FF | BRAM | DSP | Fmax (MHz) | Dynamic power (mW) |
|---|---|--:|--:|--:|--:|--:|--:|
| `bf16_add_l1` | FRAC_W=7, LATENCY=1 | 273 | 21 | 0.0 | 0 | 202 | 14 |
| `bf16_add_l3` | FRAC_W=7, LATENCY=3 | 281 | 83 | 0.0 | 0 | 376 | 17 |
| `bf16_mul_l1` | LATENCY=1 | 306 | 21 | 0.0 | 0 | 214 | 22 |
| `bf16_mul_l3` | LATENCY=3 | 262 | 88 | 0.0 | 0 | 343 | 18 |
| `fp32_add_l1` | LATENCY=1 | 501 | 37 | 0.0 | 0 | 144 | 30 |
| `fp32_add_l3` | LATENCY=3 | 583 | 148 | 0.0 | 0 | 234 | 39 |
| `fp32_mul_l3` | FRAC_W=23, LATENCY=3 | 612 | 172 | 0.0 | 2 | 167 | 65 |
| `bf16_widen_mul_l1` | LATENCY=1 | 348 | 37 | 0.0 | 0 | 184 | 25 |
| `bf16_widen_mul_l3` | LATENCY=3 | 307 | 105 | 0.0 | 0 | 274 | 25 |
| `fp32_to_bf16_l1` | LATENCY=1 | 30 | 21 | 0.0 | 0 | 646 | 1 |
| `bf16_fma_l1` | LATENCY=1 | 761 | 21 | 0.0 | 0 | 112 | 40 |
| `bf16_fma_l3` | LATENCY=3 | 647 | 129 | 0.0 | 0 | 232 | 39 |
| `fp32_fma_l3` | FRAC_W=23, LATENCY=3 | 1,853 | 244 | 0.0 | 2 | 128 | 133 |
| `bf16_compare` | (defaults) | 35 | 6 | 0.0 | 0 | 775 | 0 |
| `bf16_classify` | (defaults) | 13 | 11 | 0.0 | 0 | 775 | 0 |
| `bf16_to_int16` | (defaults) | 103 | 19 | 0.0 | 0 | 466 | 1 |
| `int16_to_bf16` | (defaults) | 93 | 18 | 0.0 | 0 | 492 | 3 |
| `fp32_to_int32` | FRAC_W=23, INT_W=32 | 292 | 35 | 0.0 | 0 | 352 | 7 |
| `int32_to_fp32` | FRAC_W=23, INT_W=32 | 223 | 34 | 0.0 | 0 | 309 | 6 |

- **Vivado**: Vivado 2025.2, part `xczu7ev-ffvc1156-2-e` (ZCU104), out-of-context, placed and routed. Fmax is the lowest of three limits: the worst logic path, 1 / (clock period − WNS); the minimum clock period of the cells used, from the pulse-width checks of the timing report (637 MHz for a RAMB36); and the 775 MHz limit of the clock buffer (DS925, speed grade -2), which an out-of-context run does not contain. BRAM counts RAMB36 tiles (a RAMB18 is 0.5).
- **Dynamic power** is Vivado's vectorless estimate at the constrained clock, so compare it between configurations, not against measurements.
- n/a means the run is missing or failed. Raw tool reports are not committed; the parsed CSV files are in [`ppa/results/`](ppa/results/).
<!-- PPA-TABLE:END -->

![LUTs, flip-flops and Fmax per configuration](docs/img/ppa.png)

All runs used a 2.5 ns constraint (400 MHz). The comparison, the classification, the narrowing conversion and the BF16 integer conversions meet it. The adders, multipliers, fused multiply-adds and FP32 integer conversions do not, so constrain them at the period their Fmax allows. Three register stages raise the BF16 adder from 202 to 376 MHz and the BF16 fused multiply-add from 112 to 232 MHz. The FP32 fused multiply-add closes at 128 MHz with three stages.

The [Yosys resource snapshot](ppa/results/ppa_yosys.csv) records the 19
configurations mapped to UltraScale+ primitives. Reproduce the mapping with
`make synth`. The script writes resource counts to
`build/synth/resources.csv`.

## Verification

The independent Python model represents finite values as integer magnitudes
scaled by powers of two and uses exact arithmetic before rounding. Icarus
checks result bits, exception flags and cycle-level valid timing. The suite
includes exhaustive operand pairs in two tiny formats, every BF16 encoding
for widening conversion, directed single-precision and BF16 boundaries,
deterministic random vectors, continuous traffic, bubbles and reset while
a transaction is pending. NumPy independently cross-checks random FP32
addition and multiplication result bits. The default suite checks 5,325,751
RTL results and 100,000 NumPy comparisons.

The fused multiply-add is checked on every operand triple of a format with
three exponent bits and two fraction bits, at every latency, and on directed
and random BF16 and FP32 triples whose addend is placed at chosen distances
from the product. Integer conversion covers every BF16 value into 8, 16 and
32 bits in both rounding modes, and every 16-bit integer into BF16 and FP32.
NumPy cross-checks random FP32 comparisons and 32-bit integer conversions,
and exact rational arithmetic confirms that each fused result is the nearest
float.

Rounding is to nearest, ties to even, throughout. Division, square root and
the other rounding modes are outside the current release.

## Run locally

Use Python 3.10 or later, NumPy, Icarus Verilog and Verilator.

```bash
python -m pip install numpy
make lint test
make quick                  # smaller simulation
make full                   # million-pair randomized sweeps
make synth                  # optional Yosys resource mapping
```

- `rtl/` contains synthesizable Verilog and shared arithmetic stages.
- `fpref/` contains the exact integer Python model.
- `tb/`, `tests/` and `scripts/` contain verification and reporting tools.
- `ppa/` contains synthesis and implementation inputs.

## License

MIT. See [LICENSE](LICENSE).
