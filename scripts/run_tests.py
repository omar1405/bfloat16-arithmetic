"""Drive Icarus with exact software predictions, bubbles and resets."""

import argparse
import itertools
from pathlib import Path
import random
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

from fpref import BF16, FP32, Format, add, convert, multiply

OPS = {"add": 0, "mul": 1, "convert": 2}
SEED = 4722026


def boundaries(fmt):
    sign_mask = 1 << fmt.sign_position
    fraction = (1 << fmt.frac_width) - 1
    boundary_fractions = (0, 1, 2, fraction >> 1, (fraction >> 1) + 1, fraction - 1, fraction)
    return tuple(
        sign | (exponent << fmt.frac_width) | mantissa
        for sign in (0, sign_mask)
        for exponent in range(fmt.max_exp_code + 1)
        for mantissa in boundary_fractions
    )


def binary_vectors(fmt, count, rng):
    vals = boundaries(fmt)
    special = vals[:7] + vals[-7:] + vals[len(vals)//2-7:len(vals)//2+7]
    for a in vals:
        yield a, rng.choice(special)
        yield a, a ^ (1 << fmt.sign_position)
    yield from itertools.product(special, repeat=2)
    for _ in range(count):
        a = rng.getrandbits(fmt.sign_position + 1)
        b = rng.getrandbits(fmt.sign_position + 1)
        yield a, b


def narrowing_vectors(count, rng):
    mask = (1 << (FP32.frac_width - BF16.frac_width)) - 1
    midpoint = (mask + 1) >> 1
    low_patterns = (0, 1, midpoint - 1, midpoint, midpoint + 1, mask)
    for upper in boundaries(BF16):
        for low in low_patterns:
            yield (upper << 16) | low, 0
    for _ in range(count):
        yield rng.getrandbits(32), 0


def emit_vectors(path, op, source, dest, vectors):
    rng = random.Random(SEED + 1)
    with path.open("w", encoding="ascii") as stream:
        # The reset arrives before the three-register pipe has drained.
        stream.write("1 1 0 0 0 0\n0 1 0 0 0 0\n1 1 0 0 0 0\n")
        for index, (a, b) in enumerate(vectors):
            if index > 127 and rng.randrange(11) == 0:
                stream.write("0 0 0 0 0 0\n")
            if op == "add":
                result, flags = add(a, b, source)
            elif op == "mul":
                result, flags = multiply(a, b, source, dest)
            else:
                result, flags = convert(a, source, dest)
            stream.write(f"0 1 {a:x} {b:x} {result:x} {flags:x}\n")


def run_case(name, op, source, dest, vectors, latencies, work, rtl):
    expected_file = work / f"{name}.txt"
    emit_vectors(expected_file, op, source, dest, vectors)
    checked = 0
    for latency in latencies:
        bench = work / f"{name}_{latency}.vvp"
        params = {
            "OP": OPS[op], "EXP_W": source.exp_width, "IN_FRAC_W": source.frac_width,
            "OUT_FRAC_W": dest.frac_width, "LATENCY": latency,
        }
        wrapper = bench.with_suffix(".v")
        overrides = ", ".join(f".{key}({value})" for key, value in params.items())
        wrapper.write_text(
            f"module configured_tb; tb_float #({overrides}) testbench(); endmodule\n",
            encoding="ascii",
        )
        subprocess.run(
            ["iverilog", "-g2005", "-s", "configured_tb", "-o", str(bench),
             *rtl, "tb/tb_float.v", str(wrapper)], cwd=ROOT, check=True,
        )
        result = subprocess.run(
            ["vvp", str(bench), f"+vectors={expected_file}"],
            cwd=ROOT, capture_output=True, text=True,
        )
        match = re.search(r"^PASS (\d+) checked results", result.stdout, re.MULTILINE)
        if result.returncode != 0 or match is None:
            raise RuntimeError(f"{name} LATENCY={latency}\n{result.stdout}{result.stderr}")
        print(f"{name} LATENCY={latency}: {result.stdout.splitlines()[0]}", flush=True)
        checked += int(match[1])
    return checked


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--quick", action="store_true")
    mode.add_argument("--full", action="store_true")
    args = parser.parse_args()
    rng = random.Random(SEED)
    work = ROOT / "build" / "sim"
    work.mkdir(parents=True, exist_ok=True)
    rtl = [line for line in (ROOT / "ppa/files.txt").read_text().splitlines() if line]
    random_pairs = 500 if args.quick else 25_000
    if args.full:
        random_pairs = 1_000_000
    latencies = range(4)
    wide_latencies = (0, 3) if args.quick else latencies
    if args.full:
        wide_latencies = (3,)
    checked = 0

    tiny_formats = (Format(3, 2),) if args.quick else (Format(3, 2), Format(4, 3))
    for fmt in tiny_formats:
        values = range(1 << (fmt.sign_position + 1))
        for op in ("add", "mul"):
            checked += run_case(
                f"tiny_e{fmt.exp_width}f{fmt.frac_width}_{op}", op, fmt, fmt,
                itertools.product(values, repeat=2), latencies, work, rtl,
            )

    for op, source, dest in (
        ("add", BF16, BF16), ("add", FP32, FP32), ("mul", BF16, BF16),
        ("mul", BF16, FP32), ("mul", FP32, FP32),
    ):
        checked += run_case(
            f"{op}_{source.frac_width}_{dest.frac_width}", op, source, dest,
            binary_vectors(source, random_pairs, rng), wide_latencies, work, rtl,
        )

    bf16_values = ((bits, 0) for bits in range(65_536 if not args.quick else 2_048))
    checked += run_case("widen", "convert", BF16, FP32, bf16_values, wide_latencies, work, rtl)
    checked += run_case(
        "narrow", "convert", FP32, BF16,
        narrowing_vectors(random_pairs, rng), wide_latencies, work, rtl,
    )
    print(f"PASS {checked:,} simulated results and flags total")


if __name__ == "__main__":
    main()
