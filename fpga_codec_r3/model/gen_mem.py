#!/usr/bin/env python3
"""
gen_mem.py -- memory-file generator and checksum reference for the Tier-1 design.

Produces the two files the FPGA design loads with $readmemh:

  images.mem          2 * W*H lines, 2 hex digits each. Image 0 first, then
                      image 1 (selected by SW[3]); raster order, row-major.
  ref_checksums.mem   64 lines, 8 hex digits each. Index = img*32 + q*4 + kind
                      kind 0 = compressed-stream checksum
                      kind 1 = reconstruction checksum
                      kind 2 = number of 16-bit words in the compressed stream

Checksum (identical to rtl/codec_ctrl.v): standard CRC-32, i.e. zlib.crc32
  compressed : words 0..nwords-1 in stream order, each 16-bit word as two bytes,
               low byte first (little endian)
  recon      : the reconstructed pixel bytes in 8x8-block raster order
               (block row, block col, row in block, col in block)

Usage
  python gen_mem.py --selftest
        identity-codec check against the RTL simulation (tb_codec_top)
  python gen_mem.py --images a.png b.png --model bitexact_model --out data/
        bitexact_model must provide
            encode(img_u8_2d, q_index) -> list[int]   (16-bit stream words)
            decode(words, q_index, h, w) -> img_u8_2d (bit-exact reconstruction)
"""
import argparse
import importlib
import os
import struct
import sys
import zlib

import numpy as np

MASK = 0xFFFFFFFF
Q_PRESETS = (5, 10, 20, 30, 50, 70, 85, 95)      # q_sel 0..7


def crc_words(words):
    """CRC-32 of 16-bit stream words (little-endian bytes)."""
    return zlib.crc32(struct.pack("<%dH" % len(words), *[int(w) & 0xFFFF for w in words]))


def crc_pixels(pixels):
    """CRC-32 of pixel bytes."""
    return zlib.crc32(bytes(int(p) & 0xFF for p in pixels))


def block_raster(img):
    """Pixels in the order pix_out writes them: block by block, row by row."""
    h, w = img.shape
    for by in range(h // 8):
        for bx in range(w // 8):
            for r in range(8):
                for c in range(8):
                    yield img[by * 8 + r, bx * 8 + c]


def load_gray(path, size=256):
    from PIL import Image
    im = Image.open(path).convert("L").resize((size, size))
    return np.asarray(im, dtype=np.uint8)


def write_images_mem(path, images):
    with open(path, "w") as f:
        for img in images:
            for v in img.reshape(-1):
                f.write("%02X\n" % int(v))


def write_ref_mem(path, entries):
    """entries[(img, q_index)] = (cs_cmp, cs_rec, nwords); missing -> zeros."""
    with open(path, "w") as f:
        for img in range(2):
            for q in range(8):
                cs_c, cs_r, n = entries.get((img, q), (0, 0, 0))
                for kind_val in (cs_c, cs_r, n, 0):
                    f.write("%08X\n" % (kind_val & MASK))


def selftest(mem_path):
    """Identity codec exactly as in tb/stubs/datapath_stubs.v (32x32 test image).

    The expected values for image 0 are the ones printed by tb_codec_top
    ("expected: cs_cmp=... cs_rec=..."), i.e. the RTL CRC and zlib agree.
    """
    with open(mem_path) as f:
        data = [int(x, 16) for x in f.read().split()]
    rtl = {0: (0x54766201, 0xA2D78308)}
    ok = True
    for image in range(2):
        img = np.array(data[image * 1024:(image + 1) * 1024], dtype=np.uint8).reshape(32, 32)
        px = list(block_raster(img))
        words = [(int(p) - 128) & 0xFFF for p in px]     # stub word = {4'b0, (p-128)[11:0]}
        cs_c, cs_r = crc_words(words), crc_pixels(px)
        print("image %d: cs_cmp=%08X cs_rec=%08X nwords=%d" % (image, cs_c, cs_r, len(words)))
        if image in rtl and (cs_c, cs_r) != rtl[image]:
            ok = False
    print("SELFTEST", "PASS" if ok else "FAIL")
    return ok


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--selftest", action="store_true")
    ap.add_argument("--images", nargs=2, metavar=("IMG0", "IMG1"))
    ap.add_argument("--model", default="bitexact_model")
    ap.add_argument("--size", type=int, default=256)
    ap.add_argument("--out", default="data")
    args = ap.parse_args()

    if args.selftest:
        here = os.path.dirname(os.path.abspath(__file__))
        sys.exit(0 if selftest(os.path.join(here, "..", "tb", "data", "images_32.mem")) else 1)

    if not args.images:
        ap.error("give --images IMG0 IMG1 (or --selftest)")

    model = importlib.import_module(args.model)
    imgs = [load_gray(p, args.size) for p in args.images]
    os.makedirs(args.out, exist_ok=True)
    write_images_mem(os.path.join(args.out, "images.mem"), imgs)

    entries = {}
    for i, img in enumerate(imgs):
        for q in range(8):
            words = model.encode(img, q)
            rec = model.decode(words, q, args.size, args.size)
            entries[(i, q)] = (crc_words(words), crc_pixels(block_raster(rec)), len(words))
            print("img %d q=%2d: %6d words  CR=%.2f" %
                  (i, Q_PRESETS[q], len(words), args.size * args.size * 8 / (16.0 * len(words))))
    write_ref_mem(os.path.join(args.out, "ref_checksums.mem"), entries)
    print("wrote", args.out)


if __name__ == "__main__":
    main()
