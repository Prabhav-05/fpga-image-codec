"""
config.py -- single source of truth for every bit-level decision in the codec.

EEE F314 Group 04, R4 (Verification).  This version describes the RTL the
team actually wrote (rtl_fixed/*.sv).  Tables that live in
the RTL (quantizer reciprocals, dequantizer Q values, IDCT Q15 matrix) are
READ FROM THE .sv FILES, so if R1/R2 edit a table the model follows
automatically.  Run  python run_all.py  after any RTL change.
"""
import math
import re
from pathlib import Path
import numpy as np

RTL = Path(__file__).resolve().parent.parent / "rtl_fixed"

# ---------------------------------------------------------------- image ----
IMG_W = 256                  # pixels per row
IMG_H = 256                  # rows
BLOCK = 8                    # 8x8 blocks
PIX_BITS = 8                 # unsigned 8-bit grayscale
LEVEL_SHIFT = 128            # dct2d_stream subtracts it, idct2d_core adds it back
BLOCKS_X = IMG_W // BLOCK    # 32
BLOCKS_Y = IMG_H // BLOCK    # 32
N_BLOCKS = BLOCKS_X * BLOCKS_Y   # 1024
# Block order (compressor_top scanner / decompressor_top writer): block-row
# major, pixels inside a block in raster order.

# The two images preloaded into the board's image memory (SW[3] picks one);
# names from prepare_images.py.                                  ASSUMPTION (R3)
BOARD_IMAGES = ["img_cameraman", "img_astronaut"]

# ------------------------------------------------------------- 2-D DCT ----
# dct.sv: 8-point butterfly DCT with fixed constants.  Each output k is
#   X[k] = (acc_k + 2^(s_k - 1)) >>> s_k,  s_k = DCT_SHIFT[k] + SHIFT_ADJ,
# truncated (wrapped, not saturated) to OUT_W bits.
DCT_C4 = 11585                          # round(cos(pi/4)/2 * 2^15)
DCT_C2, DCT_S2 = 30274, 12540           # round(cos(pi/8) * 2^15), round(sin(pi/8) * 2^15)
DCT_ODD = (38531, 25745, 45451, 9041)   # (c1+c7)/2, (c1-c7)/2, (c3+c5)/2, (c3-c5)/2  * 2^16
                                        # (25745 is truncated; round() gives 25746)
DCT_SHIFT = (15, 17, 16, 17, 15, 17, 16, 17)
DCT_ROW_ADJ, DCT_ROW_BITS = -4, 18      # dct2d_core row pass: keeps 4 fraction bits
DCT_COL_ADJ, COEF_BITS = 4, 12          # column pass: removes them, 12-bit output
# Pass order: rows first, then columns (dct2d_core transposes between them).

# ---------------------------------------------------------- quantizer ----
Q_LEVELS = 4                            # Q_level[1:0]
QUALITY_NAMES = ["0: IJG quality 8 (coarsest)", "1: IJG quality 30",
                 "2: IJG quality 75", "3: IJG quality 90 (finest)"]
RECIP_SHIFT = 16
# quantizer.sv:  q = (c * R + 2^15) >>> 16   (round half up on the SIGNED value)
# dequantizer.sv: c' = q * Q, 20-bit output (no saturation; overflow flag if > 20 bits)
DEQ_BITS = 20

# ------------------------------------------------------------------ IDCT ----
# idct.sv / idct2d_core.sv: Q15 matrix, full-precision products, columns
# first then rows, ONE rounding at the end:
#   pixel = clip(((sum + 2^29) >>> 30) + 128, 0, 255)
IDCT_FRAC = 30

# ------------------------------------------------------- RLE token format ----
# rle_encoder.sv: 19-bit tokens, type in [18:17]
TYPE_AC, TYPE_ZRL, TYPE_EOB, TYPE_DC = 0, 1, 2, 3
#   DC  : {2'b11, 4'b0000, dc_diff[12:0]}    dc_diff = DC - previous block's DC
#                                            (previous DC = 0 after reset)
#   AC  : {2'b00, run[3:0], level[11], level[11:0]}   level != 0, run 0..15
#   ZRL : {2'b01, 17'b0}                     16 zeros, only before a non-zero AC
#   EOB : {2'b10, 17'b0}                     ALWAYS ends a block
TOKEN_BITS = 19

# --------------------------------------------- compressed BRAM memory map ----
# 32-bit words.  addr 0 = {24'h434F4D ("COM"), 6'd1, Q_level}; addr 1 = 1024;
# addr 2.. = one token per word in bits [18:0].
HEADER_MAGIC, HEADER_VERSION = 0x434F4D, 1
TOKEN_BASE = 2
MAX_TOKENS = 66560                      # 65 x 1024: the worst case always fits
BRAM_WORD_BITS = 32


# ======================================================== RTL table parsing ====
def _rtl(name):
    return (RTL / name).read_text()


def _level_tables(src, width):
    out = []
    for lvl in ("00", "01", "10", "11"):
        m = re.search(r"2'b%s:\s*\w+\s*=\s*\{(.*?)\};" % lvl, src, re.S)
        vals = [int(v) for v in re.findall(r"%d'd(\d+)" % width, m.group(1))]
        if len(vals) != 64:
            raise ValueError(f"could not read the Q_level {lvl} table ({len(vals)} values)")
        out.append(np.array(vals, dtype=np.int64).reshape(8, 8))
    return np.stack(out)


def recip_tables():
    """[4, 8, 8] reciprocal ROM from quantizer.sv, indexed [Q_level, v, u]."""
    return _level_tables(_rtl("quantizer.sv"), 17)


def quant_tables():
    """[4, 8, 8] Q values from dequantizer.sv, indexed [Q_level, v, u]."""
    return _level_tables(_rtl("dequantizer.sv"), 8)


def idct_matrix_q15():
    """[8, 8] Q15 matrix CQ[k][n] from idct.sv (x[n] = sum_k X[k] * CQ[k][n])."""
    src = _rtl("idct.sv")
    cq = np.zeros((8, 8), dtype=np.int64)
    cq[0, :] = int(re.search(r"3'd0:\s*c_q15\s*=\s*16'sd(\d+)", src).group(1))
    for k in range(1, 8):
        body = re.search(r"3'd%d: begin\s*case \(n\)(.*?)endcase" % k, src, re.S).group(1)
        for n, v in re.findall(r"(\d):c_q15=(-?\d+)", body):
            cq[k, int(n)] = int(v)
    return cq


def dct_matrix_float():
    """8x8 orthonormal DCT-II matrix C[k][n] in double precision."""
    c = np.zeros((8, 8))
    for k in range(8):
        ck = 1 / math.sqrt(2) if k == 0 else 1.0
        for n in range(8):
            c[k, n] = ck / 2 * math.cos((2 * n + 1) * k * math.pi / 16)
    return c


def zigzag_order():
    """ZZ[i] = raster index (8*v + u) of the i-th coefficient in zigzag order."""
    order = []
    for s in range(15):
        cells = [(v, s - v) for v in range(s + 1) if v < 8 and s - v < 8]
        if s % 2 == 0:
            cells.reverse()
        order += [8 * v + u for v, u in cells]
    return np.array(order, dtype=np.int64)


def check_tables():
    """Cross-checks that should hold for the RTL tables; returns a list of problems."""
    probs = []
    R, Q = recip_tables(), quant_tables()
    if not (np.floor(65536 / Q + 0.5).astype(np.int64) == R).all():
        probs.append("quantizer R != round(65536 / dequantizer Q) somewhere")
    if not (np.floor(dct_matrix_float() * 32768 + 0.5).astype(np.int64) == idct_matrix_q15()).all():
        probs.append("idct.sv Q15 matrix differs from round(C * 2^15)")
    return probs


if __name__ == "__main__":
    print("Q tables (from dequantizer.sv), row 0 per level:")
    for l, t in enumerate(quant_tables()):
        print("  ", QUALITY_NAMES[l], t[0])
    print("table cross-checks:", check_tables() or "all consistent")
    print("zigzag:", zigzag_order().tolist())
