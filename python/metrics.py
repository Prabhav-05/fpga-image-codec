"""
metrics.py -- image quality and compression metrics for the rate-distortion study.
"""
import numpy as np
import config as cfg


def mse(a, b):
    return float(np.mean((np.asarray(a, float) - np.asarray(b, float)) ** 2))


def psnr(ref, test):
    """Peak signal-to-noise ratio in dB for 8-bit images (inf if identical)."""
    e = mse(ref, test)
    return float("inf") if e == 0 else 10 * np.log10(255.0 ** 2 / e)


def ssim(ref, test):
    """Structural similarity (Wang et al. 2004), 7x7 Gaussian-free window as in
    scikit-image's default; uses scikit-image when installed."""
    try:
        from skimage.metrics import structural_similarity
        return float(structural_similarity(np.asarray(ref), np.asarray(test),
                                           data_range=255))
    except ImportError:                       # small fallback, global statistics
        x, y = np.asarray(ref, float), np.asarray(test, float)
        c1, c2 = (0.01 * 255) ** 2, (0.03 * 255) ** 2
        mx, my = x.mean(), y.mean()
        vx, vy = x.var(), y.var()
        cxy = ((x - mx) * (y - my)).mean()
        return float((2 * mx * my + c1) * (2 * cxy + c2) /
                     ((mx ** 2 + my ** 2 + c1) * (vx + vy + c2)))


def compression_ratio(n_tokens):
    """Raw image bits / compressed bits, with 19-bit tokens packed (+2 header words)."""
    raw = cfg.IMG_W * cfg.IMG_H * cfg.PIX_BITS
    return raw / (n_tokens * cfg.TOKEN_BITS + 2 * cfg.BRAM_WORD_BITS)


def stored_ratio(n_tokens):
    """Raw image bits / BRAM bits actually used (one 32-bit word per token)."""
    raw = cfg.IMG_W * cfg.IMG_H * cfg.PIX_BITS
    return raw / ((n_tokens + cfg.TOKEN_BASE) * cfg.BRAM_WORD_BITS)


def bits_per_pixel(n_tokens):
    """19-bit tokens, packed."""
    return n_tokens * cfg.TOKEN_BITS / (cfg.IMG_W * cfg.IMG_H)
