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

from fpref import BF16, FP32, Format, add, classify, compare, convert, fma, from_int, multiply, to_int

OPS = {"add": 0, "mul": 1, "convert": 2}
EXTRA_OPS = {"fma": 0, "compare": 1, "classify": 2, "to_int": 3, "from_int": 4}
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


def fma_vectors(fmt, count, rng):
    """Boundary triples, then random triples; half of the random ones are built
    so that the product and the addend nearly cancel or lie many bits apart."""
    vals = boundaries(fmt)
    special = vals[:7] + vals[-7:] + vals[len(vals)//2-7:len(vals)//2+7]
    yield from itertools.product(special[::3], repeat=3)
    width = fmt.sign_position + 1
    exp_mask = fmt.max_exp_code << fmt.frac_width
    for a in vals:
        yield a, rng.choice(special), rng.choice(vals)
        yield a, rng.choice(vals), rng.choice(special)
        # a * 1 - a and a * 1 + a
        one = fmt.bias << fmt.frac_width
        yield a, one, a ^ (1 << fmt.sign_position)
        yield a, one, a
    for index in range(count):
        a, b, c = (rng.getrandbits(width) for _ in range(3))
        if index % 2:
            # put the exponent of c within a few binades of the product's, or
            # a chosen distance above or below it
            ea, eb = (a & exp_mask) >> fmt.frac_width, (b & exp_mask) >> fmt.frac_width
            spread = rng.choice((0, 0, 0, 1, 2, fmt.frac_width, fmt.frac_width + 2, 2 * fmt.frac_width + 3,
                                 3 * fmt.frac_width + 6))
            ec = ea + eb - fmt.bias + rng.choice((-1, 1)) * spread + rng.randrange(-1, 2)
            if 0 <= ec < fmt.max_exp_code:
                c = (c & ~exp_mask) | (ec << fmt.frac_width)
        yield a, b, c


def integer_patterns(width, count, rng):
    top = 1 << (width - 1)
    for value in (0, 1, 2, 3, top - 1, top, top + 1, 2 * top - 1, 2 * top - 2):
        yield value
    for bit in range(width):
        for delta in (-1, 0, 1):
            yield ((1 << bit) + delta) % (2 * top)
            yield (-(1 << bit) + delta) % (2 * top)
    for _ in range(count):
        yield rng.getrandbits(rng.randrange(1, width + 1)) ^ (rng.getrandbits(1) * (2 * top - 1))


def emit_extra(path, op, fmt, int_w, mode, vectors):
    rng = random.Random(SEED + 2)
    with path.open("w", encoding="ascii") as stream:
        # Reset, one operation on zeros, then a reset before it has drained.
        vectors = itertools.chain((("reset", 0, 0), (0, 0, 0), ("reset", 0, 0)), vectors)
        for index, (a, b, c) in enumerate(vectors):
            if index > 130 and rng.randrange(11) == 0:
                stream.write("0 0 0 0 0 0 0\n")
            if a == "reset":
                stream.write("1 1 0 0 0 0 0\n")
                continue
            if op == "fma":
                result, flags = fma(a, b, c, fmt)
            elif op == "compare":
                result, flags = compare(a, b, fmt, signaling=bool(mode))
            elif op == "classify":
                result, flags = classify(a, fmt), 0
            elif op == "to_int":
                result, flags = to_int(a, fmt, int_w, toward_zero=bool(mode))
            else:
                result, flags = from_int(a, int_w, fmt)
            stream.write(f"0 1 {a:x} {b:x} {c:x} {result:x} {flags:x}\n")


def run_extra(name, op, fmt, vectors, latencies, work, rtl, int_w=16, mode=0):
    expected_file = work / f"{name}.txt"
    emit_extra(expected_file, op, fmt, int_w, mode, vectors)
    checked = 0
    for latency in latencies:
        bench = work / f"{name}_{latency}.vvp"
        params = {"OP": EXTRA_OPS[op], "EXP_W": fmt.exp_width, "FRAC_W": fmt.frac_width,
                  "INT_W": int_w, "MODE": mode, "LATENCY": latency}
        wrapper = bench.with_suffix(".v")
        overrides = ", ".join(f".{key}({value})" for key, value in params.items())
        wrapper.write_text(
            f"module configured_tb; tb_float_ops #({overrides}) testbench(); endmodule\n",
            encoding="ascii",
        )
        subprocess.run(
            ["iverilog", "-g2005", "-s", "configured_tb", "-o", str(bench),
             *rtl, "tb/tb_float_ops.v", str(wrapper)], cwd=ROOT, check=True,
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


def extra_cases(args, rng, random_pairs, latencies, wide_latencies, fma_deep, work, rtl):
    checked = 0
    # Exhaustive in the smallest format: every triple for the fused multiply-add,
    # every pair for the comparison, every value for the rest.
    tiny = Format(3, 2)
    values = range(1 << (tiny.sign_position + 1))
    checked += run_extra("tiny_fma", "fma", tiny, itertools.product(values, repeat=3),
                         (*latencies, *fma_deep), work, rtl)
    for mode in (0, 1):
        checked += run_extra(f"tiny_compare_{mode}", "compare", tiny,
                             ((a, b, 0) for a, b in itertools.product(values, repeat=2)),
                             (0, 1), work, rtl, mode=mode)
    if not args.quick:
        # Four exponent bits and three fraction bits: every pair a, b with every
        # 16th value of c, at a different offset for each pair.
        small = Format(4, 3)
        values = range(1 << (small.sign_position + 1))
        triples = ((a, b, c) for a, b in itertools.product(values, repeat=2)
                   for c in range((a * 7 + b) % 16, 256, 16))
        checked += run_extra("small_fma", "fma", small, triples, (8,), work, rtl)

    for fmt in (BF16, FP32):
        tag = fmt.frac_width
        checked += run_extra(f"fma_{tag}", "fma", fmt, fma_vectors(fmt, random_pairs, rng),
                             (*wide_latencies, *fma_deep), work, rtl)
        for mode in (0, 1):
            checked += run_extra(f"compare_{tag}_{mode}", "compare", fmt,
                                 ((a, b, 0) for a, b in binary_vectors(fmt, random_pairs, rng)),
                                 (1,), work, rtl, mode=mode)

    every_bf16 = range(65_536 if not args.quick else 4_096)
    step = 1 if not args.quick else 16
    checked += run_extra("classify_7", "classify", BF16, ((a * step, 0, 0) for a in every_bf16), (0, 1), work, rtl)
    checked += run_extra("classify_23", "classify", FP32,
                         ((a, 0, 0) for a, _ in binary_vectors(FP32, random_pairs, rng)), (1,), work, rtl)
    for int_w in (8, 16, 32):
        for mode in (0, 1):
            checked += run_extra(f"to_int{int_w}_7_{mode}", "to_int", BF16,
                                 ((a * step, 0, 0) for a in every_bf16), (1,), work, rtl,
                                 int_w=int_w, mode=mode)
    for int_w in (8, 32, 64):
        for mode in (0, 1):
            checked += run_extra(f"to_int{int_w}_23_{mode}", "to_int", FP32,
                                 ((a, 0, 0) for a, _ in binary_vectors(FP32, random_pairs, rng)),
                                 (1,), work, rtl, int_w=int_w, mode=mode)
    for fmt, int_w in ((BF16, 16), (BF16, 8), (BF16, 32), (FP32, 16), (FP32, 32), (FP32, 64), (Format(3, 2), 8)):
        vectors = range(65_536) if int_w == 16 and not args.quick else integer_patterns(int_w, random_pairs, rng)
        if int_w == 8:
            vectors = range(256)
        checked += run_extra(f"from_int{int_w}_e{fmt.exp_width}f{fmt.frac_width}", "from_int", fmt,
                             ((a, 0, 0) for a in vectors), (0, 1) if int_w == 16 else (1,),
                             work, rtl, int_w=int_w)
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
    # Register depths with a stage placement of their own: 0 to 5 for addition,
    # 0 to 6 for multiplication, 0 to 8 for the fused multiply-add.
    latencies = range(4)
    wide_latencies = (0, 3) if args.quick else latencies
    if args.full:
        wide_latencies = (3,)
    deep = {"add": (4, 5), "mul": (4, 5, 6), "fma": (5, 8) if args.quick else (4, 5, 6, 7, 8)}
    checked = 0

    tiny_formats = (Format(3, 2),) if args.quick else (Format(3, 2), Format(4, 3))
    for fmt in tiny_formats:
        values = range(1 << (fmt.sign_position + 1))
        for op in ("add", "mul"):
            checked += run_case(
                f"tiny_e{fmt.exp_width}f{fmt.frac_width}_{op}", op, fmt, fmt,
                itertools.product(values, repeat=2), (*latencies, *deep[op]), work, rtl,
            )

    for op, source, dest in (
        ("add", BF16, BF16), ("add", FP32, FP32), ("mul", BF16, BF16),
        ("mul", BF16, FP32), ("mul", FP32, FP32),
    ):
        checked += run_case(
            f"{op}_{source.frac_width}_{dest.frac_width}", op, source, dest,
            binary_vectors(source, random_pairs, rng), (*wide_latencies, *deep[op]), work, rtl,
        )

    bf16_values = ((bits, 0) for bits in range(65_536 if not args.quick else 2_048))
    checked += run_case("widen", "convert", BF16, FP32, bf16_values, wide_latencies, work, rtl)
    checked += run_case(
        "narrow", "convert", FP32, BF16,
        narrowing_vectors(random_pairs, rng), wide_latencies, work, rtl,
    )
    checked += extra_cases(args, rng, random_pairs, latencies, wide_latencies, deep["fma"], work, rtl)
    print(f"PASS {checked:,} simulated results and flags total")


if __name__ == "__main__":
    main()
