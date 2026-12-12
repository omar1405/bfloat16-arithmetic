"""Draw the adder stages and the BF16 rounding error near unity."""

from pathlib import Path
import sys

import matplotlib
matplotlib.use("Agg")
matplotlib.rcParams["svg.hashsalt"] = "bfloat16-arithmetic"
matplotlib.rcParams["svg.fonttype"] = "none"
import matplotlib.pyplot as plt
from matplotlib.patches import FancyBboxPatch
import numpy as np

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

from fpref import BF16, FP32, convert

OUT = ROOT / "docs" / "img"
BLUE, ORANGE, GREEN, PURPLE = "#257de0", "#f47230", "#00b894", "#8e5cd9"


def stages():
    fig, ax = plt.subplots(figsize=(8.7, 2.2))
    ax.set(xlim=(0, 8.7), ylim=(0, 2.2))
    ax.axis("off")
    chunks = (
        ("Unpack\nand order", BLUE), ("Align smaller\nsignificand", ORANGE),
        ("Add or\nsubtract", GREEN), ("Normalize, round\nand pack", PURPLE),
    )
    for idx, (label, color) in enumerate(chunks):
        x = 0.24 + 2.12 * idx
        ax.add_patch(FancyBboxPatch((x, .80), 1.79, .74, boxstyle="round,pad=0.03",
                                    linewidth=1.7, edgecolor=color, facecolor="white"))
        ax.text(x + .895, 1.16, label, ha="center", va="center", color="#191919", fontsize=10)
        if idx < len(chunks) - 1:
            ax.annotate("", xy=(x + 2.09, 1.16), xytext=(x + 1.83, 1.16),
                        arrowprops={"arrowstyle": "->", "color": "#666666", "lw": 1.2})
    ax.text(4.35, .32, "LATENCY 3 places registers after alignment, arithmetic and output packing.",
            ha="center", fontsize=9, color="#666666")
    fig.savefig(OUT / "adder-stages.png", dpi=150, bbox_inches="tight", pad_inches=.08)
    svg = OUT / "adder-stages.svg"
    fig.savefig(svg, bbox_inches="tight", pad_inches=.08, metadata={"Date": None})
    svg.write_text("\n".join(line.rstrip() for line in svg.read_text(encoding="utf-8").splitlines())
                   + "\n", encoding="utf-8")
    plt.close(fig)


def rounding():
    offsets = np.arange(0, 131073, 256, dtype=np.int64)
    bits = offsets + 0x3F800000
    rounded = np.array([convert(int(x), FP32, BF16)[0] for x in bits], dtype=np.int64)
    error_ulp = ((rounded << 16) - bits) / 65536
    fig, ax = plt.subplots(figsize=(7.4, 2.8), layout="constrained")
    ax.plot(offsets / 65536, error_ulp, color=BLUE, linewidth=1.7)
    ax.axhline(.5, color=ORANGE, linestyle="--", linewidth=1)
    ax.axhline(-.5, color=ORANGE, linestyle="--", linewidth=1)
    ax.set(xlabel="FP32 input offset from 1 (BF16 ulp)", ylabel="Rounding error (ulp)",
           xlim=(0, 2), ylim=(-.62, .62), yticks=(-.5, 0, .5))
    ax.grid(color="#e6e6e6")
    fig.savefig(OUT / "bf16-rounding.png", dpi=150)
    plt.close(fig)


if __name__ == "__main__":
    OUT.mkdir(parents=True, exist_ok=True)
    stages()
    rounding()
