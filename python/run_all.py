"""
run_all.py -- one command for the whole R4 flow.

    python run_all.py            # images -> self-test -> IEEE 1180 -> vectors -> report
    python run_all.py --sim      # ...and run every testbench in Verilator

Run it again whenever config.py changes or new images land in images/input.
"""
import json
import os
import shutil
import subprocess
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent
REPORT = ROOT / "reports"


def step(title, cmd):
    print(f"\n=== {title} ===", flush=True)
    r = subprocess.run(cmd, cwd=HERE)
    if r.returncode:
        sys.exit(f"{title} FAILED")


def rd_report():
    """Rate-distortion table + plot from vectors/manifest.json."""
    rows = json.loads((ROOT / "vectors" / "manifest.json").read_text())
    REPORT.mkdir(exist_ok=True)
    keys = ("image", "q_level", "tokens", "bpp", "cr", "cr_stored", "psnr", "ssim", "psnr_float")
    lines = ["image,q_level,tokens,bits_per_pixel,compression_ratio_packed,"
             "compression_ratio_as_stored,psnr_db,ssim,psnr_float_db"]
    for r in rows:
        lines.append(",".join(str(r.get(k, "")) for k in keys))
    (REPORT / "rate_distortion.csv").write_text("\n".join(lines) + "\n")
    try:
        import matplotlib
        matplotlib.use("Agg")
        import matplotlib.pyplot as plt
        fig, ax = plt.subplots(figsize=(6.5, 4))
        for name in dict.fromkeys(r["image"] for r in rows):
            pts = [(r["bpp"], r["psnr"]) for r in rows
                   if r["image"] == name and r["psnr"] < 99]
            if pts:
                ax.plot(*zip(*pts), marker="o", label=name)
        ax.set_xlabel("bits per pixel (19-bit tokens)")
        ax.set_ylabel("PSNR (dB)")
        ax.set_title("Rate-distortion, 4 Q levels")
        ax.grid(alpha=0.3); ax.legend(fontsize=7)
        fig.tight_layout(); fig.savefig(REPORT / "rate_distortion.png", dpi=130)
    except ImportError:
        pass
    print("report written to", REPORT)


def main():
    py = sys.executable
    step("1/5 prepare images", [py, "prepare_images.py"])
    step("2/5 model self-test (incl. tables read from rtl/)", [py, "selftest.py"])
    step("3/5 IEEE 1180 IDCT accuracy", [py, "ieee1180.py"])
    step("4/5 generate vectors", [py, "gen_vectors.py", "--stages"])
    print("\n=== 5/5 rate-distortion report ===")
    rd_report()
    if "--sim" in sys.argv:
        if shutil.which(os.environ.get("VERILATOR", "verilator")) is None:
            sys.exit("verilator not found: install Verilator >= 5.026, or in Vivado run sim/run_vivado.tcl")
        step("simulation (Verilator)", ["bash", str(ROOT / "sim" / "run_verilator.sh")])


if __name__ == "__main__":
    main()
