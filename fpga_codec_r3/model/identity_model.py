"""identity_model.py -- model of the SIMULATION-ONLY identity codec (tb/stubs/datapath_stubs.v).
Use it to generate images.mem / ref_checksums.mem for the first board bring-up:
    python gen_mem.py --images a.png b.png --model identity_model --out ../data
Replace by R4's bit-accurate model once the real modules are in."""
import numpy as np

def _blocks(h, w):
    for by in range(h // 8):
        for bx in range(w // 8):
            for r in range(8):
                for c in range(8):
                    yield by * 8 + r, bx * 8 + c

def encode(img, q):
    h, w = img.shape
    return [(int(img[y, x]) - 128) & 0xFFF for y, x in _blocks(h, w)]

def decode(words, q, h, w):
    out = np.zeros((h, w), np.uint8)
    for wd, (y, x) in zip(words, _blocks(h, w)):
        v = wd - 0x1000 if wd >= 0x800 else wd
        out[y, x] = v + 128
    return out
