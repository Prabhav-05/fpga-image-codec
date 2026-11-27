"""
compare_dumps.py -- explain a testbench failure in detail.

Every testbench writes what the DUT actually produced (dct2d_actual.mem,
idct2d_actual.mem, recon_actual.mem ...).  This script lines it up against the
expected vector file and tells you WHERE it goes wrong.

    python compare_dumps.py EXPECTED ACTUAL --bits 12
    python compare_dumps.py ../vectors/full/img_cameraman/q3/recon.mem \\
           ../sim/build/recon_actual.mem --bits 8 --image diff.png

--bits   width of each value; 8 = unsigned pixels, anything else signed (default 12)
--image  for 65536-pixel dumps: save expected | actual | error x32 side by side
"""
import argparse
import numpy as np


def load(path, bits):
    v = np.array([int(l, 16) for l in open(path) if l.strip() and not l.startswith("//")],
                 dtype=np.int64)
    if bits != 8:                             # 8-bit = unsigned pixels, others signed
        v = np.where(v >= 1 << (bits - 1), v - (1 << bits), v)
    return v


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("expected"); ap.add_argument("actual")
    ap.add_argument("--bits", type=int, default=12)
    ap.add_argument("--block", type=int, default=64)
    ap.add_argument("--image")
    a = ap.parse_args()
    e, g = load(a.expected, a.bits), load(a.actual, a.bits)
    n = min(len(e), len(g))
    if len(e) != len(g):
        print(f"LENGTH differs: expected {len(e)} values, got {len(g)}")
    bad = np.nonzero(e[:n] != g[:n])[0]
    print(f"{n} values compared, {len(bad)} differ")
    if len(bad):
        d = g[bad] - e[bad]
        print(f"error range {d.min()} .. {d.max()}, |error| = 1 for {np.mean(np.abs(d) == 1) * 100:.1f}%")
        blocks = np.unique(bad // a.block)
        print(f"{len(blocks)} blocks affected; first: {blocks[:10].tolist()}")
        pos = np.bincount(bad % a.block, minlength=a.block)
        print("mismatches per position in block (8x8):")
        print(pos.reshape(-1, 8) if a.block == 64 else pos)
        for i in bad[:10]:
            print(f"  #{i}: block {i // a.block}, pos {i % a.block}: expected {e[i]}, got {g[i]}")
    if a.image and n == 65536:
        from PIL import Image
        ex, ac = e[:n].reshape(256, 256), g[:n].reshape(256, 256)
        err = np.clip(np.abs(ex - ac) * 32, 0, 255)
        Image.fromarray(np.hstack([ex, ac, err]).astype(np.uint8)).save(a.image)
        print("saved expected | actual | error x32 to", a.image)


if __name__ == "__main__":
    main()
