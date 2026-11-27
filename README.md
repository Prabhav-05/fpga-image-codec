# FPGA Image Codec on ZedBoard

A JPEG-style grayscale image compressor and decompressor in Verilog and SystemVerilog, running at **100 MHz** on the **Zynq-7000 XC7Z020**. The programmable logic processes 256 × 256, 8-bit frames at four quality levels. A Cortex-A9 application transfers frames over USB-UART, while VGA displays the original and reconstruction side by side.

| 256 × 256 input | Q0 reconstruction | Q3 reconstruction |
|:---:|:---:|:---:|
| <img src="assets/demo/input.png" width="200" alt="Original grayscale cat frame"> | <img src="assets/demo/q0.png" width="200" alt="Cat frame reconstructed at the coarsest quality"> | <img src="assets/demo/q3.png" width="200" alt="Cat frame reconstructed at the finest quality"> |

The reconstructions above came from the ZedBoard. Photo source is the `chelsea` sample distributed by scikit-image.

## Architecture

```mermaid
flowchart LR
    PC["Python uploader"] <-->|USB-UART| PS["Cortex-A9 firmware"]
    PS <-->|AXI GPIO mailbox| Ctrl["Codec controller"]
    Ctrl -. start and status .-> Enc["Compressor"]
    Ctrl -. start and status .-> Dec["Decompressor"]
    Input["Image BRAM"] --> Enc --> Tokens["Compressed BRAM"] --> Dec --> Output["Reconstruction BRAM"]
    Input --> VGA["VGA display"]
    Output --> VGA
```

The compressor level-shifts 8 × 8 pixel blocks, applies a fixed-point 2D DCT, quantizes, zigzag-scans, and emits differential DC and run-length AC tokens. The decoder reverses those steps and clips the reconstructed pixels. The custom 19-bit tokens occupy 32-bit BRAM words. Playback uses the included decoder.

The job controller latches the selected quality, starts encoding, reads back compressed memory for CRC-32, and then starts decoding. The decoder and CRC check share a read port in separate phases. VGA uses independent ports on the two image memories.

## Results

| Measurement | Routed 100 MHz build |
|---|---:|
| Compression per frame | ~0.68 ms |
| Decompression per natural-image frame | ~0.7–1.2 ms |
| Full USB-UART round trip | ~11.4 s |
| Slice LUTs | 10,746 / 53,200 (20.20%) |
| BRAM tiles | 108 / 140 (77.14%) |
| DSP48E1 slices | 113 / 220 (51.36%) |
| Worst setup / hold slack | +0.063 ns / +0.010 ns |
| Estimated on-chip power | 2.272 W |

The team checked 15 board-returned frames against the Python model pixel by pixel. See the [engineering report](docs/engineering-report.md) for the test evidence, power breakdown, and measurement limits, and the [rate–distortion data](reports/rate_distortion.csv) for PSNR and SSIM.

## Reproduce

**Python reference and test vectors**

```sh
python -m pip install -r requirements.txt
python python/run_all.py
```

This prepares sample and synthetic frames, checks the fixed-point model, runs the IEEE 1180-style IDCT test, and generates vectors and a rate–distortion report. The complete vector corpus is generated locally.

**RTL simulation** from a Vivado Tcl shell or a terminal with the Vivado environment loaded:

```sh
vivado -mode batch -source sim/run_vivado.tcl -tclargs rtl_fixed full
```

See [verification](docs/verification.md) for quick tests, Verilator, and the end-to-end BRAM test.

**ZedBoard build and demo** with Vivado/Vitis 2020.1 and the Avnet ZedBoard board files:

```sh
vivado -mode batch -source fpga_codec_r3/vivado/build_uart.tcl
xsct fpga_codec_r3/sw/build_firmware.tcl
```

Program the bitstream, initialize the Zynq PS, and launch the firmware before running the uploader. The [board setup and protocol guide](fpga_codec_r3/sw/README.md) has the full procedure, switch map, and a host command example.

## Repository map

| Path | Contents |
|---|---|
| [rtl_fixed/](rtl_fixed/) | Final fixed-point transform, quantization, zigzag, and RLE datapaths |
| [fpga_codec_r3/](fpga_codec_r3/) | Board integration RTL, BRAM, controller, VGA, constraints, build scripts, and ARM firmware |
| [python/](python/) | Reference codec, vector generator, and analysis |
| [tb/](tb/) and [sim/](sim/) | Self-checking datapath testbenches and simulator runners |
| [docs/](docs/) and [reports/](reports/) | Engineering write-up, demo guide, and historical measurements |

## Team

Group 04, EEE F314 FPGA-Based System Design, BITS Pilani Hyderabad Campus. Team members were Prabhav Sudhindra Uppoor, Ojas Srivastava, Dhanush Kumar Dhathrika, and Abhyudai Srivastava. Project supervision by Prof. Kanika Monga.
