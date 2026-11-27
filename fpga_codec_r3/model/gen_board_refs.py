"""Generate Tier 1 CRC references for the two images in data/images.mem."""

from pathlib import Path
import sys
import zlib

import numpy as np

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT.parent / "python"))
from codec_model import compress, decompress, image_to_blocks


def main():
    data = ROOT / "data"
    pixels = np.array(
        [int(word, 16) for word in (data / "images.mem").read_text().split()],
        dtype=np.uint8,
    ).reshape(2, 256, 256)
    references = [0] * 64
    for image_index, image in enumerate(pixels):
        for quality in range(4):
            words = compress(image, quality)["words"]
            recon = decompress(words)["recon"]
            index = image_index * 32 + quality * 4
            references[index:index + 3] = [
                zlib.crc32(words.astype("<u4").tobytes()),
                zlib.crc32(image_to_blocks(recon).astype(np.uint8).tobytes()),
                len(words),
            ]
    (data / "ref_checksums.mem").write_text(
        "".join(f"{value:08x}\n" for value in references), encoding="ascii"
    )


if __name__ == "__main__":
    main()
