"""
ieee1180.py -- IEEE Std 1180-1990 accuracy test for the fixed-point IDCT.

Procedure (per the standard): for each input range (L, H) and sign, make
10 000 random 8x8 blocks with the standard's generator, take the double-
precision forward DCT, round and clip to [-2048, 2047], then compare the
hardware IDCT arithmetic (codec_model.idct_kernel: idct2d_core before its
+128 level shift) against a double-precision IDCT that is rounded and
clipped to [-256, 255].

Pass criteria:  peak |error| <= 1, worst per-pixel MSE <= 0.06,
overall MSE <= 0.02, worst per-pixel |mean error| <= 0.015,
overall |mean error| <= 0.0015, and all-zero input gives all-zero output.
"""
import numpy as np
import config as cfg
import codec_model as cm

C = cfg.dct_matrix_float()
RANGES = [(256, 255), (5, 5), (300, 300)]
N_BLOCKS = 10000
LIMITS = dict(peak=1, pmse=0.06, omse=0.02, pme=0.015, ome=0.0015)


class Ieee1180Rand:
    """The standard's random generator (C long arithmetic, 32-bit)."""
    def __init__(self):
        self.randx = 1

    def __call__(self, L, H):
        self.randx = (self.randx * 1103515245 + 12345) & 0xFFFFFFFF
        i = self.randx & 0x7FFFFFFE
        x = i / float(0x7FFFFFFF) * (L + H + 1)
        return int(x) - L


def run_case(L, H, sign, idct=lambda F: np.clip(cm.idct_kernel(F), -256, 255)):
    rnd = Ieee1180Rand()
    blocks = np.array([[rnd(L, H) for _ in range(64)] for _ in range(N_BLOCKS)],
                      dtype=float).reshape(N_BLOCKS, 8, 8) * sign
    coef = np.clip(np.floor(C @ blocks @ C.T + 0.5), -2048, 2047)
    ref = np.clip(np.floor(C.T @ coef @ C + 0.5), -256, 255)
    test = np.asarray(idct(coef.astype(np.int64)), dtype=float)
    err = test - ref
    return dict(peak=int(np.abs(err).max()),
                pmse=float((err ** 2).mean(axis=0).max()),
                omse=float((err ** 2).mean()),
                pme=float(np.abs(err.mean(axis=0)).max()),
                ome=float(abs(err.mean())))


def run_all(verbose=True):
    rows, ok = [], True
    for L, H in RANGES:
        for sign in (+1, -1):
            r = run_case(L, H, sign)
            passed = all(r[k] <= LIMITS[k] for k in LIMITS)
            ok &= passed
            rows.append(((L, H, sign), r, passed))
            if verbose:
                print(f"range -{L}..{H} sign {sign:+d}: peak {r['peak']}  "
                      f"pMSE {r['pmse']:.4f}  oMSE {r['omse']:.5f}  "
                      f"pME {r['pme']:.4f}  oME {r['ome']:.5f}  "
                      f"{'PASS' if passed else 'FAIL'}")
    zero = cm.idct_kernel(np.zeros((1, 8, 8), dtype=np.int64))
    zero_ok = not zero.any()
    ok &= zero_ok
    if verbose:
        print("all-zero input -> all-zero output:", "PASS" if zero_ok else "FAIL")
        print("IEEE 1180:", "PASS" if ok else "FAIL")
    return ok, rows


if __name__ == "__main__":
    run_all()
