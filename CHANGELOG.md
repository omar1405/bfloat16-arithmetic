# Changelog

## 1.2.0 (2026-12-13)

- Add deeper pipelines: up to 5 stages in the adder, 6 in the multipliers and 8 in the fused multiply-add. Results at latencies 0 to 3 are unchanged.
- Raise the default `LATENCY` of the arithmetic blocks so that both formats run at 250 MHz or more. Set `LATENCY` in your instances if you relied on the old default of 1.

## 1.1.0 (2026-12-12)

- Add fused multiply-add, comparison, classification and conversion to and from signed integers.
- Extend the reference model, the regression and the unit tests to the new operators.

## 1.0.0 (2026-12-12)

- Add parameterized floating-point addition, multiplication, widening multiplication and same-exponent conversion.
- Add exact arithmetic verification and resource-mapping configurations.
