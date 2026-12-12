"""Directed flag checks and an independent NumPy cross-check for data bits."""

import unittest

import numpy as np

from fpref import BF16, FP32, INEXACT, INVALID, OVERFLOW, UNDERFLOW, add, convert, multiply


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


if __name__ == "__main__":
    unittest.main()
