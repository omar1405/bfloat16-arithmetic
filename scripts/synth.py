"""Map each selected configuration to Xilinx UltraScale+ primitives with Yosys."""

import argparse
import csv
import json
import os
from pathlib import Path
import shutil
import subprocess

ROOT = Path(__file__).resolve().parents[1]


def map_configuration(yosys, name, top, params, rtl, work):
    command_parts = [f"read_verilog {' '.join(rtl)}"]
    if params != "-":
        overrides = " ".join(f"-set {key} {value}" for key, value in
                             (setting.split("=") for setting in params.split(",")))
        command_parts.append(f"chparam {overrides} {top}")
    command_parts.extend((
        f"synth_xilinx -family xcup -top {top}",
        "flatten",
        f"tee -o {work}/{name}.json stat -json",
    ))
    subprocess.run([yosys, "-Q", "-q", "-l", f"{work}/{name}.log", "-p", "; ".join(command_parts)],
                   cwd=ROOT, check=True)
    return json.loads((ROOT / work / f"{name}.json").read_text())


def resource_row(name, report):
    cells = report["design"]["num_cells_by_type"]
    return {
        "config": name,
        "tool": " ".join(report["creator"].split()[:2]),
        "family": "xcup",
        "lut": sum(cells.get(f"LUT{width}", 0) for width in range(1, 7)),
        "ff": sum(cells.get(ff, 0) for ff in ("FDRE", "FDSE", "FDCE", "FDPE")),
        "carry4": cells.get("CARRY4", 0),
        "carry8": cells.get("CARRY8", 0),
        "dsp": cells.get("DSP48E2", 0),
    }


def write_rows(path, rows):
    with path.open("w", encoding="ascii", newline="") as stream:
        writer = csv.DictWriter(stream, fieldnames=rows[0].keys())
        writer.writeheader()
        writer.writerows(rows)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("configs", nargs="*", help="configuration names (default is every row)")
    args = parser.parse_args()
    yosys = shutil.which(os.environ.get("YOSYS", "yosys"))
    if not yosys:
        parser.error("Yosys is missing. Add it to PATH or set YOSYS.")
    work = "build/synth"
    (ROOT / work).mkdir(parents=True, exist_ok=True)
    cfg_file = ROOT / "ppa/configs.txt"
    rtl = (ROOT / "ppa/files.txt").read_text().splitlines()
    configs = [line.split() for line in cfg_file.read_text().splitlines()
               if line and not line.lstrip().startswith("#")]
    names = {cfg[0] for cfg in configs}
    unknown = set(args.configs) - names
    if unknown:
        parser.error(f"unknown configurations: {', '.join(sorted(unknown))}")

    rows = []
    for name, top, _period, params in configs:
        if args.configs and name not in args.configs:
            continue
        report = map_configuration(yosys, name, top, params, rtl, work)
        row = resource_row(name, report)
        print(f"{name}: {row['lut']} LUT, {row['ff']} FF, "
              f"{row['carry4']} CARRY4, {row['carry8']} CARRY8, {row['dsp']} DSP48E2", flush=True)
        rows.append(row)
    write_rows(ROOT / work / "resources.csv", rows)


if __name__ == "__main__":
    main()
