# Bfloat16 arithmetic

[![CI](https://github.com/omar1405/bfloat16-arithmetic/actions/workflows/ci.yml/badge.svg)](https://github.com/omar1405/bfloat16-arithmetic/actions/workflows/ci.yml)
![Verilog](https://img.shields.io/badge/RTL-Verilog--2005-%23257de0)
![MIT license](https://img.shields.io/badge/license-MIT-%2300b894)

Portable binary floating-point adders, multipliers and format converters for
FPGA datapaths. The arithmetic accepts one operation per clock and handles
subnormals, signed zeros, infinities and NaNs in round-to-nearest-even mode.

![Stages of the floating-point adder](docs/img/adder-stages.png)

## Operators

| RTL module | Default operation | Format parameters |
|---|---|---|
| `fp_add` | FP32 plus FP32 to FP32 | `EXP_W=8`, `FRAC_W=23` |
| `fp_mul` | BF16 times BF16 to BF16 | `EXP_W=8`, `FRAC_W=7` |
| `fp_mul_widen` | BF16 times BF16 to FP32 | `EXP_W=8`, `FRAC_W=7`, `OUT_FRAC_W=23` |
| `fp_convert` | FP32 to BF16 | `EXP_W=8`, `IN_FRAC_W=23`, `OUT_FRAC_W=7` |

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

## Interface and timing

| Port | Direction | Meaning |
|---|---|---|
| `clk` | Input | Rising-edge transaction clock |
| `rst` | Input | Active-high reset clears valid state at a rising edge |
| `s_valid` | Input | Marks available operands |
| `a`, `b` | Input | Floating-point operands. Conversion has only `a` |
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
the rounded result.

A NaN becomes a positive canonical quiet NaN. A signaling NaN, opposite
infinities added together or zero times infinity raises invalid. Tininess is
detected after rounding. An exact subnormal does not raise underflow.
Exact cancellation returns positive zero unless both input zeros are negative.

## PPA

The configuration list covers BF16 and FP32 arithmetic at different pipeline
depths, plus the widening product and narrowing converter. The commercial
flow table below is populated from implementation reports.

<!-- PPA-TABLE:BEGIN -->
| Config | Parameters | LUT | FF | BRAM | DSP | Fmax (MHz) | Dynamic power (mW) |
|---|---|--:|--:|--:|--:|--:|--:|
| `bf16_add_l1` | FRAC_W=7, LATENCY=1 | n/a | n/a | n/a | n/a | n/a | n/a |
| `bf16_add_l3` | FRAC_W=7, LATENCY=3 | n/a | n/a | n/a | n/a | n/a | n/a |
| `bf16_mul_l1` | LATENCY=1 | n/a | n/a | n/a | n/a | n/a | n/a |
| `bf16_mul_l3` | LATENCY=3 | n/a | n/a | n/a | n/a | n/a | n/a |
| `fp32_add_l1` | LATENCY=1 | n/a | n/a | n/a | n/a | n/a | n/a |
| `fp32_add_l3` | LATENCY=3 | n/a | n/a | n/a | n/a | n/a | n/a |
| `fp32_mul_l3` | FRAC_W=23, LATENCY=3 | n/a | n/a | n/a | n/a | n/a | n/a |
| `bf16_widen_mul_l1` | LATENCY=1 | n/a | n/a | n/a | n/a | n/a | n/a |
| `bf16_widen_mul_l3` | LATENCY=3 | n/a | n/a | n/a | n/a | n/a | n/a |
| `fp32_to_bf16_l1` | LATENCY=1 | n/a | n/a | n/a | n/a | n/a | n/a |

- **Vivado**: Vivado, part `xczu7ev-ffvc1156-2-e` (ZCU104), out-of-context, placed and routed. Fmax = 1 / (clock period − WNS), capped by the clock pulse-width limit. BRAM counts RAMB36 tiles (a RAMB18 is 0.5).
- **Dynamic power** is Vivado's vectorless estimate at the constrained clock, so compare it between configurations, not against measurements.
- n/a means the run is missing or failed. Raw tool reports are not committed; the parsed CSV files are in [`ppa/results/`](ppa/results/).
<!-- PPA-TABLE:END -->

The [Yosys resource snapshot](ppa/results/ppa_yosys.csv) records the ten
configurations mapped to UltraScale+ primitives. Reproduce the mapping with
`make synth`. The script writes resource counts to
`build/synth/resources.csv`. Timing and power require a separate
implementation run.

## Verification

The independent Python model represents finite values as integer magnitudes
scaled by powers of two and uses exact arithmetic before rounding. Icarus
checks result bits, exception flags and cycle-level valid timing. The suite
includes exhaustive operand pairs in two tiny formats, every BF16 encoding
for widening conversion, directed single-precision and BF16 boundaries,
deterministic random vectors, continuous traffic, bubbles and reset while
a transaction is pending. NumPy independently cross-checks random FP32
addition and multiplication result bits. The default suite checks 1,664,278
RTL transactions and 100,000 NumPy comparisons.

This release covers add, multiply, widening multiply and conversion at a
fixed exponent width. Fused multiply-add, comparison, classification and
integer conversion are outside the current release.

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
