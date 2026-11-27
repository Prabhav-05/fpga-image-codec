"""
prepare_images.py -- build every test image the codec is checked with, as
256x256 8-bit grayscale:

  img_*  8 standard test images that ship with scikit-image (no download)
  web_*  any image you download from the net into ../images/input/
  syn_*  synthetic edge cases aimed at specific parts of the hardware

    python prepare_images.py                      # all three sets
    python prepare_images.py extra1.jpg extra2.png  # ...plus these files

../images/processed/ is cleared and rebuilt on every run.
For each image NAME it writes to ../images/processed/:
    NAME.png   -- what the codec will actually see (open it to check the crop)
    NAME.mem   -- 65536 lines of 2-digit hex, raster order, for $readmemh / BRAM init
    NAME.coe   -- the same data as a Vivado Block Memory Generator .coe file
"""
import re
import sys
from pathlib import Path
import numpy as np
from PIL import Image, ImageOps
import config as cfg

ROOT = Path(__file__).resolve().parent.parent
INPUT_DIR = ROOT / "images" / "input"
OUT_DIR = ROOT / "images" / "processed"
IMAGE_EXT = {".jpg", ".jpeg", ".png", ".bmp", ".tif", ".tiff", ".webp", ".gif", ".pgm", ".ppm"}

# Standard test images bundled with scikit-image, chosen to span the content
# types a JPEG-style codec meets.  Name -> scikit-image function.
SAMPLE_IMAGES = {
    "img_cameraman": "camera",      # the classic test image: sharp edges + smooth sky
    "img_astronaut": "astronaut",   # face, fabric, fine detail (NASA, public domain)
    "img_coffee":    "coffee",      # smooth shading and gentle gradients
    "img_chelsea":   "chelsea",     # cat: fur texture
    "img_coins":     "coins",       # many small high-contrast details: hardest natural case
    "img_moon":      "moon",        # low contrast, mostly smooth
    "img_page":      "page",        # scanned text: hard edges, flat paper
    "img_brick":     "brick",       # regular repeating texture
}


def to_gray256(im):
    """Any PIL image -> 256x256 uint8: convert to luma (ITU-R BT.601,
    PIL mode 'L'), centre-crop to a square, Lanczos resize."""
    im = im.convert("L")
    side = min(im.size)
    left, top = (im.width - side) // 2, (im.height - side) // 2
    im = im.crop((left, top, left + side, top + side))
    im = im.resize((cfg.IMG_W, cfg.IMG_H), Image.LANCZOS)
    return np.asarray(im, dtype=np.uint8)


def file_to_gray(path):
    """Image file (any size or format) -> 256x256 uint8, EXIF rotation applied."""
    return to_gray256(ImageOps.exif_transpose(Image.open(path)))


def sample_image(key):
    """One of scikit-image's bundled images -> 256x256 uint8."""
    from skimage import data                  # needs: pip install scikit-image
    return to_gray256(Image.fromarray(np.asarray(getattr(data, key)())))


def overflow_image(rng):
    """Each block = inverse DCT of +-24 at all 64 frequencies (random signs)."""
    C = cfg.dct_matrix_float()
    F = rng.choice([-24.0, 24.0], (cfg.N_BLOCKS, 8, 8))
    blocks = np.clip(np.round(C.T @ F @ C) + cfg.LEVEL_SHIFT, 0, 255)
    b = blocks.reshape(cfg.BLOCKS_Y, cfg.BLOCKS_X, 8, 8).transpose(0, 2, 1, 3)
    return b.reshape(cfg.IMG_H, cfg.IMG_W)


def synthetic_images():
    """Edge cases that natural images rarely hit."""
    y, x = np.mgrid[0:cfg.IMG_H, 0:cfg.IMG_W]
    rng = np.random.default_rng(1180)
    imgs = {
        # all-128 -> every coefficient 0: shortest possible stream (DC 0 + EOB)
        "syn_flat": np.full((cfg.IMG_H, cfg.IMG_W), 128),
        # smooth ramp: DC + a few low AC terms per block
        "syn_gradient": (x + y) // 2,
        # 8x8-aligned checkerboard of extremes 0/255: largest DC swing,
        # exercises level shift and clamping at both ends
        "syn_blocks": np.where(((x // 8) + (y // 8)) % 2, 255, 0),
        # 1-pixel checkerboard: all energy in the highest frequency F[7][7]
        "syn_pixel_checker": np.where((x + y) % 2, 255, 0),
        # thin lines + hard edges (text-like), long zero runs with ZRLs
        "syn_edges": np.where((x % 37 < 2) | (y % 23 < 2) | ((x - y) % 61 == 0), 230, 40),
        # uniform noise: the worst case for the RLE (55 557 tokens at Q_level 3)
        "syn_noise": rng.integers(0, 256, (cfg.IMG_H, cfg.IMG_W)),
        # +-24 at every frequency: most coefficients survive quantization, a
        # dense worst case for the RLE (48 221 tokens at Q_level 3).  With the
        # team's 66 560-token BRAM region nothing can actually overflow.
        "syn_overflow": overflow_image(rng),
    }
    return {k: np.clip(v, 0, 255).astype(np.uint8) for k, v in imgs.items()}


def write_mem(img, path):
    path.write_text("\n".join(f"{int(p):02x}" for p in img.ravel()) + "\n")


def write_coe(img, path):
    body = ",\n".join(f"{int(p):02x}" for p in img.ravel())
    path.write_text("memory_initialization_radix=16;\nmemory_initialization_vector=\n"
                    + body + ";\n")


def save(name, img):
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    Image.fromarray(img).save(OUT_DIR / f"{name}.png")
    write_mem(img, OUT_DIR / f"{name}.mem")
    write_coe(img, OUT_DIR / f"{name}.coe")


def load_processed():
    """{name: uint8 image} for everything in images/processed (synthetic last)."""
    out = {}
    for p in sorted(OUT_DIR.glob("*.png"), key=lambda p: (p.stem.startswith("syn_"), p.stem)):
        out[p.stem] = np.asarray(Image.open(p).convert("L"), dtype=np.uint8)
    return out


def main(paths):
    if OUT_DIR.exists():                      # start clean: no stale images
        for f in OUT_DIR.iterdir():
            f.unlink()
    for name, img in synthetic_images().items():
        save(name, img)
    try:
        for name, key in SAMPLE_IMAGES.items():
            save(name, sample_image(key))
        print(f"{len(SAMPLE_IMAGES)} standard test images from scikit-image")
    except ImportError:
        print("scikit-image not installed (pip install scikit-image): standard set skipped")
    INPUT_DIR.mkdir(parents=True, exist_ok=True)
    extra = sorted(p for p in INPUT_DIR.glob("*") if p.suffix.lower() in IMAGE_EXT)
    extra += [Path(p) for p in paths]
    for p in extra:
        name = "web_" + re.sub(r"[^A-Za-z0-9]+", "_", p.stem).strip("_").lower()
        save(name, file_to_gray(p))
        print("converted", p.name, "->", name)
    print("images ready in", OUT_DIR)


if __name__ == "__main__":
    main(sys.argv[1:])
