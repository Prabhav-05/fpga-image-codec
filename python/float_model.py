"""
float_model.py -- ideal floating-point version of the same codec (same Q
tables, same token format), used to measure how much error the fixed-point
hardware adds.  Not bit-accurate on purpose.
"""
import numpy as np
import config as cfg
import codec_model as cm

C = cfg.dct_matrix_float()
QT = cfg.quant_tables()


def round_half_away(x):
    return np.sign(x) * np.floor(np.abs(x) + 0.5)


def fdct2d(blocks):
    return C @ np.asarray(blocks, dtype=float) @ C.T


def idct2d(coefs):
    return C.T @ np.asarray(coefs, dtype=float) @ C


def run_codec(img, qlev):
    X = cm.image_to_blocks(img).astype(float) - cfg.LEVEL_SHIFT
    q = round_half_away(fdct2d(X) / QT[qlev])
    toks = cm.rle_encode(cm.zigzag(q.astype(np.int64)))
    f = np.clip(round_half_away(idct2d(q * QT[qlev])) + cfg.LEVEL_SHIFT, 0, 255)
    return dict(quant=q.astype(np.int64), n_tokens=len(toks),
                recon=cm.blocks_to_image(f.astype(np.int64)))
