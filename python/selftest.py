"""
selftest.py -- checks that the reference model itself is right before anyone
trusts it as the golden answer.  Run:  python selftest.py
"""
import numpy as np
import config as cfg
import codec_model as cm
import float_model as fm
import metrics
import prepare_images as pi

rng = np.random.default_rng(7)
results = []


def check(name, ok, detail=""):
    results.append(bool(ok))
    print(f"[{'PASS' if ok else 'FAIL'}] {name}" + (f"  ({detail})" if detail else ""))


# 0. the tables read from the RTL agree with each other
probs = cfg.check_tables()
check("RTL tables consistent (R = round(65536/Q), IDCT = round(C*2^15))", not probs, "; ".join(probs))

# 1. zigzag
check("zigzag starts 0,1,8,16,9,2 and ends 55,62,63",
      cm.ZZ[:6].tolist() == [0, 1, 8, 16, 9, 2] and cm.ZZ[-3:].tolist() == [55, 62, 63])
b = rng.integers(-2048, 2048, (50, 8, 8))
check("inv_zigzag(zigzag(x)) == x", (cm.inv_zigzag(cm.zigzag(b)) == b).all())

# 2. fixed-point transforms against ideal maths
P = rng.integers(0, 256, (5000, 8, 8))
ideal = fm.round_half_away(fm.fdct2d(P - 128.0))
d = np.abs(cm.fdct2d(P) - ideal)
check("FDCT within 1 LSB of float", d.max() <= 1, f"max {int(d.max())}, {100 * (d == 0).mean():.2f}% exact")
check("FDCT of flat block is DC only", (cm.fdct2d(np.full((1, 8, 8), 228))[0].ravel()[1:] == 0).all())
F = rng.integers(-1024, 1024, (5000, 8, 8)) * (rng.random((5000, 8, 8)) < 0.3)
ideal = np.clip(fm.round_half_away(fm.idct2d(F)) + 128, 0, 255)
d = np.abs(cm.idct2d(F) - ideal)
check("IDCT within 1 LSB of float", d.max() <= 1, f"max {int(d.max())}, {100 * (d == 0).mean():.2f}% exact")

# 3. reciprocal quantizer vs exact rounded division
worst, mism, n = 0, 0, 0
c = rng.integers(-2048, 2048, 400)
for lv in range(cfg.Q_LEVELS):
    for i in range(64):
        Q = cm.QT[lv].ravel()[i]
        exact = fm.round_half_away(c / Q).astype(np.int64)
        coef = np.zeros((len(c), 8, 8), dtype=np.int64)
        coef.reshape(len(c), 64)[:, i] = c
        got = cm.quantize(coef, lv).reshape(len(c), 64)[:, i]
        e = np.abs(got - exact)
        worst, mism, n = max(worst, int(e.max())), mism + int((e > 0).sum()), n + len(c)
check("reciprocal quantizer within 1 of exact division", worst <= 1, f"{mism} of {n} samples differ by 1")

# 4. RLE rules (19-bit tokens, differential DC)
for name, zz, n_tok in [("all-zero block -> DC + EOB", np.zeros(64, int), 2),
                        ("all non-zero block -> 65 tokens", np.ones(64, int), 65),
                        ("run of 16 -> ZRL + AC(0,x) + EOB", np.r_[1, np.zeros(16, int), 5, np.zeros(46, int)], 4),
                        ("trailing zeros -> no ZRL", np.r_[1, 1, np.zeros(62, int)], 3)]:
    t = cm.rle_encode([zz])
    check(name, len(t) == n_tok, f"{len(t)} tokens: {[hex(x) for x in t]}")
t = cm.rle_encode([np.r_[100, np.zeros(63, int)], np.r_[90, np.zeros(63, int)]])
check("DC is differential: 100 then 90 -> +100, -10",
      cm._signed(int(t[0]) & 0x1FFF, 13) == 100 and cm._signed(int(t[2]) & 0x1FFF, 13) == -10)
Z = rng.integers(-2048, 2048, (300, 64)) * (rng.random((300, 64)) < 0.1)
check("rle_decode(rle_encode(x)) == x", (cm.rle_decode(cm.rle_encode(Z), 300) == Z).all())

# 5. end-to-end on the processed images
for name, img in pi.load_processed().items():
    for lv in (0, cfg.Q_LEVELS - 1):
        r, f = cm.run_codec(img, lv), fm.run_codec(img, lv)
        e, ef = metrics.mse(img, r["recon"]), metrics.mse(img, f["recon"])
        check(f"{name} level {lv}: fixed-point MSE within 1% + 0.25 of float",
              e <= 1.01 * ef + 0.25 and not r["overflow"], f"MSE {e:.3f} vs {ef:.3f}, {r['n_tokens']} tokens")

# 6. checksum
check("fletcher32([1,2,3]) == 0x000a0006", cm.fletcher32([1, 2, 3]) == 0x000A0006)

print(f"\n{sum(results)}/{len(results)} checks passed")
raise SystemExit(0 if all(results) else 1)
