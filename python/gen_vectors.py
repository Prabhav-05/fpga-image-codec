"""
gen_vectors.py -- write every test vector and expected result for the team RTL.

    python gen_vectors.py            # module vectors + full-image sets
    python gen_vectors.py --stages   # also dump each intermediate stream of
                                     # the board images (for ILA debugging)

All files are $readmemh hex, one value per line, two's complement at the
stated width.  Streams carry 64 values per block; per-block Q levels are in
qlev.mem.

vectors/
  dct2d_stream/    in (pixels, 8b), qlev, out (coef, 12b), n (blocks)
  quantizer/       in (coef, 12b), qlev, out (12b), n
  zigzag/          in (raster, 12b), out (zigzag, 12b), n
  rle_encoder/     in (zigzag, 12b), out (tokens, 19b), n (blocks), n_out (tokens)
  rle_decoder/     in (tokens, 19b), qlev, out (zigzag, 12b), n, n_in (tokens)
  zigzag_rev/      in (zigzag, 12b), qlev, out (raster, 12b), n
  dequantizer/     in (raster, 12b), qlev, out (20b), n
  idct2d_stream/   in (20b), out (pixels, 8b), n
  full/IMG/        image.mem; per Q level qL/: words.mem (32b BRAM image),
                   n_words.mem, recon.mem (8b raster)
  back_to_back/    two compressions without a reset in between
  rom/             board_image{0,1}.mem/.coe, board_{tokens,cs_comp,cs_recon}.mem
  manifest.json    every full-image run with its metrics
"""
import json
import math
import shutil
import sys
from pathlib import Path
import numpy as np
import config as cfg
import codec_model as cm
import float_model as fm
import metrics
import prepare_images as pi

ROOT = Path(__file__).resolve().parent.parent
VEC = ROOT / "vectors"
RNG = np.random.default_rng(2026)


# ------------------------------------------------------------- writers ----
def hexw(v, bits):
    return format(int(v) & ((1 << bits) - 1), "0%dx" % math.ceil(bits / 4))


def write(path, values, bits):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text("\n".join(hexw(v, bits) for v in np.asarray(values).ravel()) + "\n")


def write_count(path, n):
    write(path, [n], 32)


# ------------------------------------------------------------ test data ----
def sample_blocks(images, per_image):
    """Random 8x8 pixel blocks from every image, [N,8,8] unsigned."""
    out = [cm.image_to_blocks(img)[RNG.choice(cfg.N_BLOCKS, per_image, replace=False)]
           for img in images.values()]
    return np.concatenate(out)


def pixel_blocks(images, per_image=24):
    y, x = np.indices((8, 8))
    edge = np.stack([np.zeros((8, 8)), np.full((8, 8), 255), np.full((8, 8), 128),
                     np.where((x + y) % 2, 255, 0), np.where(x < 4, 0, 255),
                     np.pad([[255]], ((0, 7), (0, 7)))]).astype(np.int64)
    return np.concatenate([edge, sample_blocks(images, per_image),
                           RNG.integers(0, 256, (100, 8, 8))])


def qlevels(n):
    """Per-block Q levels: all four, in a shuffled but fixed order."""
    return RNG.integers(0, cfg.Q_LEVELS, n)


def real_coef_blocks(images, per_image=12):
    return cm.fdct2d(sample_blocks(images, per_image))


def special_zz_blocks():
    """Zigzag-ordered quantized blocks that stress every RLE rule."""
    z = np.zeros((12, 64), dtype=np.int64)
    z[1, :] = RNG.choice([-5, -1, 1, 7], 64)          # 65 tokens: worst case
    z[2, [0, 17, 63]] = [-1024, 3, -2]                # ZRL, then a non-zero at 63
    z[3, [0, 16]] = [1, 1]                            # run of exactly 15
    z[4, [0, 17]] = [1, 1]                            # run of exactly 16 -> ZRL + AC(0)
    z[5, [0, 33]] = [1, 1]                            # 32 zeros -> 2 ZRL + AC(0)
    z[6, [0, 63]] = [0, 2047]                         # 62 zeros: 3 ZRL + AC(14)
    z[7, [5]] = [-2048]                               # DC 0, most negative level
    z[8, 0] = 2047                                    # DC jumps: +2047 ...
    z[9, 0] = -2048                                   # ... then -2048: diff -4095
    z[10, 0] = 2047                                   # ... then +4095
    z[11, [0, 1, 40]] = [5, -2048, 1]
    return z


# --------------------------------------------------------- module vectors ----
def gen_modules(images):
    counts = {}

    # dct2d_stream: unsigned pixels in, coefficients out, Q level passes through
    P = pixel_blocks(images)
    ql = qlevels(len(P))
    d = VEC / "dct2d_stream"
    write(d / "in.mem", P, 8); write(d / "qlev.mem", ql, 2)
    write(d / "out.mem", cm.fdct2d(P), 12); write_count(d / "n.mem", len(P))
    counts["dct2d_stream"] = len(P)

    # quantizer: real coefficients + values at every rounding boundary
    real = real_coef_blocks(images)
    edge = np.zeros((cfg.Q_LEVELS * 2, 8, 8), dtype=np.int64)
    for lv in range(cfg.Q_LEVELS):
        Q = cm.QT[lv]
        edge[2 * lv] = Q // 2                       # just below / at half a step
        edge[2 * lv + 1] = -(Q // 2) - (Q % 2)      # negative side of the tie
    ext = np.stack([np.full((8, 8), 2047), np.full((8, 8), -2048)])
    C = np.concatenate([real, edge, ext, RNG.integers(-2048, 2048, (60, 8, 8))])
    ql = qlevels(len(C)); ql[len(real):len(real) + len(edge)] = np.repeat(np.arange(cfg.Q_LEVELS), 2)
    d = VEC / "quantizer"
    write(d / "in.mem", C, 12); write(d / "qlev.mem", ql, 2)
    write(d / "out.mem", cm.quantize(C, ql), 12); write_count(d / "n.mem", len(C))
    counts["quantizer"] = len(C)

    # zigzag / zigzag_rev
    Rb = RNG.integers(-2048, 2048, (100, 8, 8))
    d = VEC / "zigzag"
    write(d / "in.mem", Rb, 12); write(d / "out.mem", cm.zigzag(Rb), 12)
    write_count(d / "n.mem", len(Rb))
    ql = qlevels(len(Rb))
    d = VEC / "zigzag_rev"
    write(d / "in.mem", cm.zigzag(Rb), 12); write(d / "qlev.mem", ql, 2)
    write(d / "out.mem", Rb, 12); write_count(d / "n.mem", len(Rb))
    counts["zigzag"] = counts["zigzag_rev"] = len(Rb)

    # rle_encoder / rle_decoder share one block set
    realq = [cm.zigzag(cm.quantize(real_coef_blocks(images, 6), lv)) for lv in range(cfg.Q_LEVELS)]
    rand = RNG.integers(-3, 4, (100, 64)) * (RNG.random((100, 64)) < 0.15)
    Z = np.concatenate([special_zz_blocks()] + realq + [rand])
    T = cm.rle_encode(Z)
    assert (cm.rle_decode(T, len(Z)) == Z).all()
    d = VEC / "rle_encoder"
    write(d / "in.mem", Z, 12); write(d / "out.mem", T, 19)
    write_count(d / "n.mem", len(Z)); write_count(d / "n_out.mem", len(T))
    ql = qlevels(len(Z))
    d = VEC / "rle_decoder"
    write(d / "in.mem", T, 19); write(d / "qlev.mem", ql, 2); write(d / "out.mem", Z, 12)
    write_count(d / "n.mem", len(Z)); write_count(d / "n_in.mem", len(T))
    counts["rle_encoder"] = counts["rle_decoder"] = (len(Z), len(T))

    # dequantizer
    Qb = np.concatenate([cm.inv_zigzag(z) for z in realq] +
                        [RNG.integers(-2048, 2048, (40, 8, 8))])
    ql = qlevels(len(Qb))
    d = VEC / "dequantizer"
    write(d / "in.mem", Qb, 12); write(d / "qlev.mem", ql, 2)
    write(d / "out.mem", cm.dequantize(Qb, ql), 20); write_count(d / "n.mem", len(Qb))
    counts["dequantizer"] = len(Qb)

    # idct2d_stream: real dequantized data at every level + random + extremes
    realF = [cm.dequantize(cm.quantize(real_coef_blocks(images, 6), lv), lv)
             for lv in range(cfg.Q_LEVELS)]
    sparse = RNG.integers(-1500, 1501, (100, 8, 8)) * (RNG.random((100, 8, 8)) < 0.2)
    ext = np.stack([np.zeros((8, 8)), np.pad([[2047 * 24]], ((0, 7), (0, 7))),
                    np.pad([[-2048 * 24]], ((0, 7), (0, 7))), np.full((8, 8), 300)]).astype(np.int64)
    F = np.concatenate([ext] + realF + [sparse])
    d = VEC / "idct2d_stream"
    write(d / "in.mem", F, 20); write(d / "out.mem", cm.idct2d(F), 8)
    write_count(d / "n.mem", len(F))
    counts["idct2d_stream"] = len(F)
    return counts


# ----------------------------------------------------------- full images ----
def gen_full(images, stages=False):
    manifest = []
    for name, img in images.items():
        d = VEC / "full" / name
        d.mkdir(parents=True, exist_ok=True)
        pi.write_mem(img, d / "image.mem")
        for lv in range(cfg.Q_LEVELS):
            r = cm.run_codec(img, lv)
            f = fm.run_codec(img, lv)
            q = d / f"q{lv}"
            write(q / "words.mem", r["words"], 32)
            write_count(q / "n_words.mem", len(r["words"]))
            write(q / "recon.mem", r["recon"], 8)
            if stages and name in cfg.BOARD_IMAGES:
                write(q / "dct.mem", r["dct"], 12)
                write(q / "quant.mem", r["quant"], 12)
                write(q / "zz.mem", r["zz"], 12)
                write(q / "dequant.mem", r["dequant"], 20)
                write(q / "idct.mem", r["idct"], 8)
            manifest.append(dict(
                image=name, q_level=lv, tokens=int(r["n_tokens"]),
                last_dc=r["last_dc"],
                cs_orig=f"{r['cs_orig']:08x}", cs_comp=f"{r['cs_comp']:08x}",
                cs_recon=f"{r['cs_recon']:08x}",
                cr=round(metrics.compression_ratio(r["n_tokens"]), 3),
                cr_stored=round(metrics.stored_ratio(r["n_tokens"]), 3),
                bpp=round(metrics.bits_per_pixel(r["n_tokens"]), 3),
                psnr=round(metrics.psnr(img, r["recon"]), 3),
                ssim=round(metrics.ssim(img, r["recon"]), 4),
                psnr_float=round(metrics.psnr(img, f["recon"]), 3)))
    (VEC / "manifest.json").write_text(json.dumps(manifest, indent=1))
    (VEC / "full" / "index.txt").write_text(
        "\n".join(f"{m['image']} {m['q_level']}" for m in manifest) + "\n")
    # a short list for everyday runs: every level once, the flat/noise/overflow corner cases
    quick = [(n, q) for n, q in QUICK_RUNS if any(m["image"] == n for m in manifest)]
    (VEC / "full" / "quick.txt").write_text("".join(f"{n} {q}\n" for n, q in quick))
    return manifest


QUICK_RUNS = [("img_cameraman", 0), ("img_cameraman", 1), ("img_cameraman", 2),
              ("img_cameraman", 3), ("img_coins", 3), ("syn_flat", 0),
              ("syn_noise", 3), ("syn_overflow", 3)]


def gen_back_to_back(images):
    """Two compressions without a reset in between: the second image's words
    as a decoder expects them (predictor reset to 0) and as the RTL actually
    produces them (predictor carried over from image 1)."""
    a, b = cfg.BOARD_IMAGES[0], cfg.BOARD_IMAGES[1]
    first = cm.compress(images[a], 1)
    fresh = cm.compress(images[b], 2)
    carried = cm.compress(images[b], 2, prev_dc=first["last_dc"])
    d = VEC / "back_to_back"
    d.mkdir(parents=True, exist_ok=True)
    pi.write_mem(images[a], d / "image1.mem"); pi.write_mem(images[b], d / "image2.mem")
    write(d / "words1.mem", first["words"], 32)
    write(d / "words2.mem", fresh["words"], 32)
    write(d / "words2_carried.mem", carried["words"], 32)
    write_count(d / "n_words1.mem", len(first["words"]))
    write_count(d / "n_words2.mem", len(fresh["words"]))
    write(d / "recon1.mem", cm.decompress(first["words"])["recon"], 8)
    write(d / "recon2.mem", cm.decompress(fresh["words"])["recon"], 8)
    return a, b


# ---------------------------------------------------------------- board ----
def gen_board(images):
    d = VEC / "rom"
    d.mkdir(parents=True, exist_ok=True)
    toks, csc, csr = [], [], []
    for i, name in enumerate(cfg.BOARD_IMAGES):
        pi.write_mem(images[name], d / f"board_image{i}.mem")
        pi.write_coe(images[name], d / f"board_image{i}.coe")
        for lv in range(cfg.Q_LEVELS):
            r = cm.run_codec(images[name], lv)
            toks.append(r["n_tokens"]); csc.append(r["cs_comp"]); csr.append(r["cs_recon"])
    write(d / "board_tokens.mem", toks, 32)        # addr = {img_sel, Q_level}
    write(d / "board_cs_comp.mem", csc, 32)
    write(d / "board_cs_recon.mem", csr, 32)


def main():
    stages = "--stages" in sys.argv
    images = pi.load_processed()
    if not images:
        sys.exit("no images: run prepare_images.py first")
    missing = [n for n in cfg.BOARD_IMAGES if n not in images]
    if missing:
        sys.exit(f"BOARD_IMAGES not found in images/processed: {missing}")
    rank = lambda n: cfg.BOARD_IMAGES.index(n) if n in cfg.BOARD_IMAGES else len(cfg.BOARD_IMAGES)
    images = {n: images[n] for n in sorted(images, key=rank)}
    for sub in VEC.glob("*"):                       # start clean
        if sub.is_dir():
            shutil.rmtree(sub)
    for k, v in gen_modules(images).items():
        print(f"{k:14s}: {v}")
    gen_board(images)
    print("back_to_back  :", gen_back_to_back(images))
    m = gen_full(images, stages)
    print("full          : %d image x Q-level runs" % len(m))


if __name__ == "__main__":
    main()
