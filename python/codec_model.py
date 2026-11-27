"""
codec_model.py -- bit-accurate integer model of the team's RTL (rtl/*.sv).

One function per hardware block, integer arithmetic only, so every output
must equal the RTL output bit for bit.

compressor_top   : scan blocks -> dct2d_stream -> quantizer_stream -> zigzag_stream
                   -> rle_encoder_stream -> BRAM words (2 header words + tokens)
decompressor_top : BRAM words -> rle_decoder_stream -> zigzag_rev_stream
                   -> dequantizer_stream -> idct2d_stream -> image
"""
import numpy as np
import config as cfg

RT = cfg.recip_tables()                 # [Q_level][v][u]
QT = cfg.quant_tables()                 # [Q_level][v][u]
CQ = cfg.idct_matrix_q15()              # [k][n]
ZZ = cfg.zigzag_order()                 # zigzag position -> raster index


# ------------------------------------------------------------- helpers ----
def wrap(x, bits):
    """Two's-complement truncation to `bits` (what assigning to a narrower reg does)."""
    x = np.asarray(x, dtype=np.int64)
    m = 1 << bits
    return ((x + (m >> 1)) & (m - 1)) - (m >> 1)


def fletcher32(values):
    """A += d, B += A (both mod 2^16), result {B, A}.  Suggested for the board's
    checksum-match LEDs; the RTL does not compute it."""
    a = b = 0
    for d in np.asarray(values, dtype=np.int64).ravel():
        a = (a + int(d)) & 0xFFFF
        b = (b + a) & 0xFFFF
    return (b << 16) | a


# ------------------------------------------------- block scan / write-back ----
def image_to_blocks(img):
    """[256,256] uint8 -> [1024,8,8] UNSIGNED pixels in compressor_top scan order."""
    img = np.asarray(img, dtype=np.int64)
    b = img.reshape(cfg.BLOCKS_Y, 8, cfg.BLOCKS_X, 8).transpose(0, 2, 1, 3)
    return b.reshape(cfg.N_BLOCKS, 8, 8)


def blocks_to_image(blocks):
    """[1024,8,8] pixels (already 0..255) -> [256,256] in raster order."""
    b = np.asarray(blocks).reshape(cfg.BLOCKS_Y, cfg.BLOCKS_X, 8, 8).transpose(0, 2, 1, 3)
    return b.reshape(cfg.IMG_H, cfg.IMG_W).astype(np.uint8)


# -------------------------------------------------------------- dct.sv ----
def dct1d(x, shift_adj, out_w):
    """dct.sv on [..., 8] vectors: butterfly, constant multiplies, per-output
    rounding shift, wrap to out_w bits."""
    x = np.asarray(x, dtype=np.int64)
    s = [x[..., i] + x[..., 7 - i] for i in range(4)]
    d = [x[..., i] - x[..., 7 - i] for i in range(4)]
    p0, p1 = d[0] + d[3], d[1] + d[2]
    q0, q1 = d[0] - d[3], d[1] - d[2]
    v0 = s[0] + s[1] + s[2] + s[3]
    v1 = s[1] - s[2]
    v2 = s[0] - s[3]
    v3 = s[0] - s[1] - s[2] + s[3]
    A, B, C, D = cfg.DCT_ODD
    acc = [cfg.DCT_C4 * v0,
           A * p0 + B * q0 + C * p1 + D * q1,
           cfg.DCT_C2 * v2 + cfg.DCT_S2 * v1,
           D * p0 + C * q0 - A * p1 + B * q1,
           cfg.DCT_C4 * v3,
           C * p0 - D * q0 - B * p1 - A * q1,
           cfg.DCT_S2 * v2 - cfg.DCT_C2 * v1,
           -B * p0 + A * q0 + D * p1 - C * q1]
    out = []
    for k in range(8):
        sh = cfg.DCT_SHIFT[k] + shift_adj
        out.append(wrap((acc[k] + (1 << (sh - 1))) >> sh, out_w))
    return np.stack(out, axis=-1)


def fdct2d(pixels):
    """dct2d_stream + dct2d_core: [N,8,8] unsigned pixels -> [N,8,8] coefficients
    F[v][u] (row-major), 12-bit."""
    X = np.asarray(pixels, dtype=np.int64) - cfg.LEVEL_SHIFT
    T = dct1d(X, cfg.DCT_ROW_ADJ, cfg.DCT_ROW_BITS)          # rows:   T[y][u]
    F = dct1d(np.swapaxes(T, -1, -2), cfg.DCT_COL_ADJ, cfg.COEF_BITS)   # cols: [u][v]
    return np.swapaxes(F, -1, -2)


# ------------------------------------------------- quantizer / dequantizer ----
def quantize(coefs, qlev):
    """quantizer.sv: (c * R + 2^15) >>> 16, signed round-half-up, 12-bit.
    qlev is one level for all blocks or an array with one level per block."""
    c = np.asarray(coefs, dtype=np.int64)
    R = RT[np.asarray(qlev)].reshape(c.shape) if np.ndim(qlev) else RT[qlev]
    return wrap((c * R + (1 << (cfg.RECIP_SHIFT - 1))) >> cfg.RECIP_SHIFT, cfg.COEF_BITS)


def dequantize(q, qlev):
    """dequantizer.sv: q * Q, 20-bit."""
    q = np.asarray(q, dtype=np.int64)
    Q = QT[np.asarray(qlev)].reshape(q.shape) if np.ndim(qlev) else QT[qlev]
    return wrap(q * Q, cfg.DEQ_BITS)


# --------------------------------------------------------------- zigzag ----
def zigzag(blocks):
    """[N,8,8] raster -> [N,64] zigzag order."""
    return np.asarray(blocks).reshape(-1, 64)[:, ZZ]


def inv_zigzag(seq):
    """[N,64] zigzag order -> [N,8,8] raster."""
    seq = np.asarray(seq)
    out = np.zeros_like(seq)
    out[:, ZZ] = seq
    return out.reshape(-1, 8, 8)


# ------------------------------------------------------------------ RLE ----
def tok_dc(diff):
    return (cfg.TYPE_DC << 17) | (int(diff) & 0x1FFF)


def tok_ac(run, level):
    level = int(level)
    return (cfg.TYPE_AC << 17) | (run << 13) | (((level >> 11) & 1) << 12) | (level & 0xFFF)


TOK_ZRL = cfg.TYPE_ZRL << 17
TOK_EOB = cfg.TYPE_EOB << 17


def rle_encode(zz_blocks, prev_dc=0):
    """rle_encoder.sv: [N,64] zigzag coefficients -> list of 19-bit tokens.
    The DC predictor carries across blocks (and across images, until reset)."""
    toks = []
    for zz in np.asarray(zz_blocks, dtype=np.int64):
        toks.append(tok_dc(zz[0] - prev_dc))
        prev_dc = int(zz[0])
        run = 0
        for c in zz[1:]:
            if c == 0:
                run += 1
                continue
            while run >= 16:
                toks.append(TOK_ZRL)
                run -= 16
            toks.append(tok_ac(run, c))
            run = 0
        toks.append(TOK_EOB)
    return np.array(toks, dtype=np.int64)


def _signed(v, bits):
    return v - (1 << bits) if v & (1 << (bits - 1)) else v


def rle_decode(tokens, n_blocks=cfg.N_BLOCKS, prev_dc=0):
    """rle_decoder.sv: tokens -> [N,64] zigzag coefficients.
    Raises ValueError where the RTL would raise its error flag."""
    out = np.zeros((n_blocks, 64), dtype=np.int64)
    it = iter(int(t) for t in tokens)
    for b in range(n_blocks):
        t = next(it)
        if t >> 17 != cfg.TYPE_DC:
            raise ValueError(f"block {b}: expected DC token, got {t:05x}")
        dc = prev_dc + _signed(t & 0x1FFF, 13)
        if not -2048 <= dc <= 2047:
            raise ValueError(f"block {b}: DC {dc} overflows 12 bits")
        out[b, 0] = prev_dc = dc
        pos = 1
        while True:
            t = next(it)
            typ = t >> 17
            if typ == cfg.TYPE_EOB:
                break
            if typ == cfg.TYPE_ZRL:
                pos += 16
            elif typ == cfg.TYPE_AC:
                pos += (t >> 13) & 0xF
                if pos > 63:
                    raise ValueError(f"block {b}: run past coefficient 63")
                out[b, pos] = _signed(t & 0xFFF, 12)
                pos += 1
            else:
                raise ValueError(f"block {b}: DC token inside a block")
    return out


# ----------------------------------------------------------------- IDCT ----
def idct_kernel(F):
    """idct2d_core arithmetic before the level shift: [N,8,8] -> rounded
    signed samples ((sum + 2^29) >>> 30).  Columns first (intermediate kept
    to 40 bits), then rows (56 bits), no rounding in between."""
    F = np.asarray(F, dtype=np.int64)
    inter = wrap(np.einsum("...vu,vy->...yu", F, CQ), 40)        # [y][u]
    full = wrap(np.einsum("...yu,ux->...yx", inter, CQ), 56)      # [y][x]
    return (full + (1 << (cfg.IDCT_FRAC - 1))) >> cfg.IDCT_FRAC


def idct2d(F):
    """idct2d_stream: [N,8,8] dequantized coefficients -> [N,8,8] pixels 0..255."""
    return np.clip(idct_kernel(F) + cfg.LEVEL_SHIFT, 0, 255)


# --------------------------------------------------------- BRAM image ----
def header_words(qlev):
    return [(cfg.HEADER_MAGIC << 8) | (cfg.HEADER_VERSION << 2) | qlev, cfg.N_BLOCKS]


# ------------------------------------------------------------ full codec ----
def compress(img, qlev, prev_dc=0):
    """compressor_top: returns every intermediate stream and the BRAM words."""
    P = image_to_blocks(img)
    F = fdct2d(P)
    Q = quantize(F, qlev)
    Z = zigzag(Q)
    T = rle_encode(Z, prev_dc)
    words = np.array(header_words(qlev) + list(T), dtype=np.int64)
    return dict(pixels=P, dct=F, quant=Q, zz=Z, tokens=T, words=words,
                n_tokens=len(T), overflow=len(T) > cfg.MAX_TOKENS,
                last_dc=int(Z[-1, 0]))


def decompress(words):
    """decompressor_top: BRAM words -> image (checks the header like the RTL)."""
    w = [int(x) for x in words]
    if w[0] >> 2 != (cfg.HEADER_MAGIC << 6 | cfg.HEADER_VERSION) or w[1] != cfg.N_BLOCKS:
        raise ValueError("bad header")
    qlev = w[0] & 3
    Z = rle_decode(w[cfg.TOKEN_BASE:])
    Qc = inv_zigzag(Z)
    F = dequantize(Qc, qlev)
    pix = idct2d(F)
    return dict(izz=Qc, dequant=F, idct=pix, recon=blocks_to_image(pix))


def run_codec(img, qlev):
    c = compress(img, qlev)
    d = decompress(c["words"])
    words16 = []
    for wd in c["words"]:
        words16 += [int(wd) & 0xFFFF, int(wd) >> 16]
    return {**c, **d,
            "cs_orig": fletcher32(np.asarray(img).ravel()),
            "cs_comp": fletcher32(words16),
            "cs_recon": fletcher32(d["recon"].ravel())}
