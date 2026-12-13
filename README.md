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

`LATENCY` sets the number of register stages. For `LATENCY` of at least 1, a
rising edge E0 with `s_valid=1` and `rst=0` accepts operands. A synchronous
consumer samples that result at E0+`LATENCY`. At 0, the receiver samples the
combinational result at E0 and reset masks `m_valid` immediately. An input
bubble propagates through the valid pipeline. A synchronous reset discards
pending outputs and payload is unspecified while `m_valid=0`.

The interface accepts one set of operands each clock. It has no output
backpressure, so the receiving logic must consume each valid result.
The defaults of the arithmetic blocks are deep enough for 250 MHz on a Zynq
UltraScale+ in both formats. Each step up adds one register at the place in
the table. Larger values delay the rounded result, as they do from the start
in the comparison, classification and conversion blocks, whose default is 1.

| `LATENCY` | `fp_add` | `fp_mul`, `fp_mul_widen` | `fp_fma` |
|--:|---|---|---|
| 1 | result | result | result |
| 2 | aligned operands | product | product and aligned addend |
| 3 | sum | operands | sum |
| 4 | normalized sum | normalized product | normalized sum |
| 5 | compared and swapped operands | inside the product | prepared operands |
| 6 | | inside the product | inside the product |
| 7 | | | inside the product |
| 8 | | | subnormal shift |
| Default | 5 | 6, and 4 for `fp_mul_widen` | 8 |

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
| `bf16_add_l1` | FRAC_W=7, LATENCY=1 | 260 | 21 | 0.0 | 0 | 196 | 14 |
| `bf16_add_l3` | FRAC_W=7, LATENCY=3 | 268 | 84 | 0.0 | 0 | 361 | 16 |
| `bf16_add_l5` | FRAC_W=7, LATENCY=5 | 311 (14 as RAM) | 119 | 0.0 | 0 | 476 | 16 |
| `bf16_mul_l1` | LATENCY=1 | 306 | 21 | 0.0 | 0 | 214 | 22 |
| `bf16_mul_l3` | LATENCY=3 | 279 | 87 | 0.0 | 0 | 347 | 20 |
| `fp32_add_l1` | LATENCY=1 | 481 | 37 | 0.0 | 0 | 146 | 28 |
| `fp32_add_l3` | LATENCY=3 | 562 | 153 | 0.0 | 0 | 245 | 37 |
| `fp32_add_l5` | LATENCY=5 | 523 (14 as RAM) | 234 | 0.0 | 0 | 380 | 34 |
| `fp32_mul_l3` | FRAC_W=23, LATENCY=3 | 619 | 167 | 0.0 | 2 | 173 | 63 |
| `fp32_mul_l6` | FRAC_W=23, LATENCY=6 | 532 (21 as RAM) | 260 | 0.0 | 2 | 292 | 57 |
| `bf16_widen_mul_l1` | LATENCY=1 | 348 | 37 | 0.0 | 0 | 184 | 25 |
| `bf16_widen_mul_l3` | LATENCY=3 | 307 | 105 | 0.0 | 0 | 274 | 25 |
| `bf16_widen_mul_l4` | LATENCY=4 | 296 | 137 | 0.0 | 0 | 360 | 19 |
| `fp32_to_bf16_l1` | LATENCY=1 | 30 | 21 | 0.0 | 0 | 646 | 1 |
| `bf16_fma_l1` | LATENCY=1 | 723 | 21 | 0.0 | 0 | 108 | 43 |
| `bf16_fma_l3` | LATENCY=3 | 658 | 139 | 0.0 | 0 | 217 | 40 |
| `bf16_fma_l6` | LATENCY=6 | 579 (6 as RAM) | 301 | 0.0 | 0 | 475 | 35 |
| `fp32_fma_l3` | FRAC_W=23, LATENCY=3 | 1,682 | 255 | 0.0 | 2 | 126 | 126 |
| `fp32_fma_l8` | FRAC_W=23, LATENCY=8 | 1,357 (23 as RAM) | 639 | 0.0 | 2 | 297 | 90 |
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

The goal is 250 MHz or more. Every block in the table reaches it at its default `LATENCY` or with fewer stages. Vivado gets a tighter 2.5 ns constraint, so that the reported Fmax is the limit of the design and not of the constraint. The rows with fewer stages show what each stage buys: the FP32 fused multiply-add goes from 126 MHz with three stages to 297 MHz with eight, and needs 19% fewer LUTs. Use a short pipeline only where a low latency matters more than the clock.

The [Yosys resource snapshot](ppa/results/ppa_yosys.csv) records the 25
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
addition and multiplication result bits. The default suite checks 7,816,367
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
