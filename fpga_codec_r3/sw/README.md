# ZedBoard USB-UART codec

The Zynq ARM receives binary images over the board's USB-UART port at
115,200 baud, 8N1. The firmware buffers one full frame in PS memory, then
writes its pixels into PL image BRAM through an AXI GPIO mailbox. The
FPGA compresses and reconstructs each frame.
The host can request a reconstructed PNG or receive only the completion
status and compressed word count. Uploads run one at a time.

## Build and run

1. From the workspace root, build the hardware using the Vivado Tcl shell:

   ```text
   vivado -mode batch -source fpga_codec_r3/vivado/build_uart.tcl
   ```

   The build uses the installed Avnet ZedBoard preset and writes
   `codec_uart.xsa`, `codec_uart.bit`, and the timing and utilization
   reports under `fpga_codec_r3/vivado/uart_build_100`. The codec and
   mailbox run at 100 MHz and the VGA pixel enable is 25 MHz.
   To generate only the block design and hardware handoff, append
   `-tclargs prepare`. If synthesis completed and implementation was
   interrupted, append `-tclargs route-only` to resume from the saved
   synthesis checkpoint. Pass `50mhz` to build the 50 MHz variant.
2. In a Vitis 2020.1 command shell, build the standalone Cortex-A9 firmware:

   ```text
   xsct fpga_codec_r3/sw/build_firmware.tcl
   ```

   The script writes `uart_codec.elf` beside the hardware build. For
   Vivado and SDK 2017.2, the hardware export is `codec_uart.hdf`.
   Import it into SDK and build `uart_codec.c` in a standalone
   **Empty Application** for `ps7_cortexa9_0`.
3. Connect ordinary data cables to the board's **USB PROG** and
   **USB-UART** connectors. The PROG port is the onboard JTAG adapter.
   Boot in JTAG
   mode, program `codec_uart.bit`, and run the ELF with the **Launch on
   Hardware** configuration. Enable PS initialization so the debugger runs the
   generated `ps7_init` sequence before launching the application. The
   firmware waits for binary requests without printing a startup message.
4. On the laptop, close any terminal attached to the UART COM port and run:

   ```powershell
   python -m pip install pillow pyserial
   python fpga_codec_r3/sw/send_images.py COM25 first.jpg second.png
   ```

   Substitute the ZedBoard COM port. Set the quality level on the board
   with SW[1:0] before sending. The script converts each image to
   grayscale, center-crops it to square and resizes it to 256×256, and saves
   three files under `images/`:

   | Folder | File |
   | --- | --- |
   | `images/input/` | a copy of the image as given |
   | `images/greyscaled/` | `<name>.png`, the 256×256 grayscale frame sent to the board |
   | `images/output/` | `<name>_output_<level>.png`, the FPGA's reconstruction |

   `<level>` is the quality level (0–3) the board reports it used. Compare
   the output pixels with the software model when validating an upload.

   After the uploads the script keeps listening until you press Ctrl+C.
   Each time the board re-runs the last image by itself (SW[1:0] moved or
   BTNC pressed), the firmware sends the new reconstruction and the script
   saves it as `images/output/<name>_output_<level>.png`, overwriting an
   earlier result at the same level. Add `--no-watch` to exit straight after
   the uploads, or give no images to only listen (files are then named
   `board_output_<level>.png`).
   Note that `python/prepare_images.py` also picks up everything in
   `images/input/` as extra test images.

## Board controls

| Control | Function |
| --- | --- |
| BTNC | Start: re-run the codec on the last uploaded image at the selected quality |
| BTND | Reset the codec, mailbox and VGA. The uploaded image is kept; the ARM keeps running |
| SW[1:0] | Quality 0–3. Moving the switches after the first run restarts the codec at the new level |
| SW[5:4] | VGA right pane: 00 reconstructed, 01 error ×4, 10 error ×16, 11 error ×64 |
| SW[3:2] | Unused (images come from the PC) |

Uploads from `send_images.py` run at the level set on SW[1:0]. Moving the
switches or pressing BTNC while the PC is uploading makes that upload fail
with "FPGA upload failed"; send it again.

Quality levels (standard JPEG luminance table scaled to these IJG quality
factors): Q0 = quality 8 (coarsest), Q1 = 30, Q2 = 75, Q3 = 90 (finest).

LEDs: LD0 busy, LD1 done, LD2 overflow, LD5 timeout, LD7 heartbeat. LD3,
LD4 and LD6 belong to the standalone build's on-chip reference check and
stay off here, because uploaded images are checked on the PC.

The VGA status bar under the two panes is a four-segment quality meter:
segments 0 to the current level are lit, so Q0 lights one segment and Q3
lights all four.

## Serial protocol

Each request is `ZC01`, one quality byte, one flags byte, two zero bytes,
then exactly 65,536 row-major grayscale bytes. The quality byte is 0–3 to
force a level, or 0xFF to use the board's SW[1:0] (what `send_images.py`
sends). Flags bit 0 requests reconstruction. Wait for the complete response
before sending another image.

Each response is `ZR01`, one status byte, one flags byte, the quality level
the codec ran at (0–3), one zero byte, and a 32-bit little-endian
compressed word count. Status 0 means success. On success with flags bit 0
set, 65,536 row-major reconstructed bytes follow.

While waiting for a request, the firmware also watches the codec. When a
run started on the board (switches or BTNC) finishes, it sends the same
12-byte header with magic `ZB01`, followed by the 65,536 reconstructed
bytes. A request that arrives while such a push is being sent is lost; the
script detects this, saves the pushed frame and sends the request again.

## Simulate the ARM-to-codec interface

```powershell
./fpga_codec_r3/tb/run_dataflow.ps1 -VivadoBin C:/Xilinx/Vivado/2020.1/bin -Uart
```

The test drives the GPIO mailbox directly. It uploads two complete images
in sequence, checks that writes and result reads are rejected while busy,
and compares the reconstructed pixels with the Python reference vectors.
