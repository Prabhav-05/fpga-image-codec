"""Send images to the ZedBoard's bare-metal codec application.

    python fpga_codec_r3/sw/send_images.py COM25 photo.jpg other.png

The quality level is chosen on the board with SW[1:0]; the board reports the
level it used. For every image the script saves, under work/images/:

    input/<name>.<ext>                 a copy of the image as given
    greyscaled/<name>.png              the 256x256 grayscale frame that is sent
    output/<name>_output_<level>.png   the FPGA's reconstruction

After the uploads the script keeps listening (Ctrl+C to stop). Each time the
board re-runs the last image by itself (SW[1:0] moved or BTNC pressed), the
new reconstruction is saved as output/<name>_output_<level>.png. Run it with
no images to just listen; results are then named board_output_<level>.png.
Pass --no-watch to exit after the uploads.
"""

import argparse
from pathlib import Path
import shutil
import struct
from time import monotonic

from PIL import Image, ImageOps
import serial


SIZE = (256, 256)
PIXELS = SIZE[0] * SIZE[1]
RETURN_IMAGE = 1
BOARD_QUALITY = 0xFF          # quality byte meaning "use the board's SW[1:0]"
REQUEST = struct.Struct("<4sBBH")
REPLY = struct.Struct("<4sBBBBI")   # magic, status, flags, level, reserved, words
# 'ZR01' answers a request; 'ZB01' is pushed after a run started on the board.
REQUEST_REPLY, BOARD_PUSH = b"ZR01", b"ZB01"
POLL = 0.5                          # serial read timeout; keeps Ctrl+C responsive
ERRORS = {
    1: "invalid request header (is the board running the latest firmware?"
       " Relaunch uart_codec from Vitis.)",
    2: "FPGA upload failed (was BTNC pressed or SW[1:0] moved during the upload?)",
    3: "FPGA codec run failed",
    4: "FPGA readback failed",
}

WORK = Path(__file__).resolve().parents[2]
IMAGES = WORK / "images"
INPUT_DIR = IMAGES / "input"
GREY_DIR = IMAGES / "greyscaled"
OUTPUT_DIR = IMAGES / "output"


def read_exact(port, length, limit=15.0):
    data = bytearray()
    deadline = monotonic() + limit
    while len(data) < length:
        chunk = port.read(length - len(data))
        if chunk:
            data += chunk
        elif monotonic() > deadline:
            raise TimeoutError(f"Board sent {len(data)} of {length} expected bytes")
    return bytes(data)


def read_message(port, wait_forever=False, limit=15.0):
    """Find the next 'ZR01'/'ZB01' header; returns (magic, level, words)."""
    window = b""
    deadline = monotonic() + limit
    while window not in (REQUEST_REPLY, BOARD_PUSH):
        byte = port.read(1)
        if not byte:
            if not wait_forever and monotonic() > deadline:
                raise TimeoutError("No response from the board")
            continue
        window = (window + byte)[-4:]
    magic, status, flags, level, reserved, words = REPLY.unpack(
        window + read_exact(port, REPLY.size - 4)
    )
    if reserved:
        raise ValueError("Invalid board response. Check the COM port and firmware.")
    if status:
        raise RuntimeError(ERRORS.get(status, f"board returned status {status}"))
    if flags != RETURN_IMAGE or level > 3 or not 2 <= words <= 66562:
        raise ValueError("Unexpected response flags, level or compressed word count")
    return magic, level, words


def save_output(port, name, level, words, started, note=""):
    reconstructed = read_exact(port, PIXELS)
    output = OUTPUT_DIR / f"{name}_output_{level}.png"
    Image.frombytes("L", SIZE, reconstructed).save(output)
    timing = f", {monotonic() - started:.2f} s" if started else ""
    print(f"{note}{name}: Q{level}, {words} compressed words{timing} -> "
          f"{output.relative_to(WORK)}", flush=True)


def prepare(path):
    """Copy the original to images/input and save the 256x256 grayscale frame."""
    copy = INPUT_DIR / path.name
    if copy.resolve() != path.resolve():
        shutil.copy2(path, copy)
    with Image.open(path) as source:
        image = ImageOps.fit(
            ImageOps.exif_transpose(source).convert("L"),
            SIZE,
            method=Image.Resampling.LANCZOS,
        )
    image.save(GREY_DIR / f"{path.stem}.png")
    return image.tobytes()


def run_image(port, path, previous):
    """Upload one image; returns its name for later board re-runs."""
    pixels = prepare(path)
    request = REQUEST.pack(b"ZC01", BOARD_QUALITY, RETURN_IMAGE, 0) + pixels
    for attempt in range(2):
        start = monotonic()
        if port.write(request) != len(request):
            raise OSError("Incomplete UART write")
        port.flush()
        magic, level, words = read_message(port)
        if magic == REQUEST_REPLY:
            save_output(port, path.stem, level, words, start)
            return path.stem
        # The board was pushing a re-run of the previous image, so this
        # request was not received. Save that result, then send again.
        save_output(port, previous, level, words, None, note="Board re-run: ")
    raise RuntimeError("Board kept sending re-runs; send the image again")


def watch(port, name):
    print("Listening for board re-runs (move SW[1:0] or press BTNC). "
          "Press Ctrl+C to stop.", flush=True)
    while True:
        magic, level, words = read_message(port, wait_forever=True)
        if magic == BOARD_PUSH:
            save_output(port, name, level, words, None, note="Board re-run: ")


def main():
    parser = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    parser.add_argument("port", help="ZedBoard USB-UART serial port, e.g. COM25")
    parser.add_argument("images", nargs="*", type=Path)
    parser.add_argument("--no-watch", action="store_true",
                        help="exit after the uploads instead of listening")
    args = parser.parse_args()
    if not args.images and args.no_watch:
        parser.error("give at least one image, or leave out --no-watch")

    missing = [str(p) for p in args.images if not p.is_file()]
    if missing:
        parser.exit(1, f"Image not found: {', '.join(missing)}\n")
    for folder in (INPUT_DIR, GREY_DIR, OUTPUT_DIR):
        folder.mkdir(parents=True, exist_ok=True)

    try:
        with serial.Serial(args.port, 115200, timeout=POLL, write_timeout=15) as port:
            port.reset_input_buffer()
            name = "board"
            for path in args.images:
                name = run_image(port, path, name)
            if not args.no_watch:
                watch(port, name)
    except KeyboardInterrupt:
        print("Stopped.")
    except (OSError, ValueError, RuntimeError) as error:
        parser.exit(1, f"UART batch failed: {error}\n")


if __name__ == "__main__":
    main()
