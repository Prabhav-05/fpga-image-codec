# Engineering Report

## Design

The encoder scans the input BRAM in 8 × 8 block order. A fixed-point separable DCT concentrates energy into low-frequency coefficients, and the quantizer applies one of four JPEG luminance tables. Zigzag ordering groups trailing zeros for the RLE encoder. The decoder expands those tokens, dequantizes, applies the IDCT, and writes the reconstruction. Ready/valid handshakes and block buffers allow stages to stall without losing samples.

The control FSM sequences CLEAR, ENCODE, CHECK, and DECODE. It computes a CRC over the stored compressed words and tracks reconstruction writes. The Cortex-A9 firmware uses a toggle/acknowledge AXI GPIO mailbox to issue commands. A separate VGA read path displays frames while the host interface handles upload and readback.

## Verification and timing closure

- The Python fixed-point model generated stage-by-stage and full-image reference vectors. The team verified 15 reconstructed frames returned by the board against the model.
- The report records a compressor gate-level test at 100 MHz in Vivado 2020.2. The isolated compressor processed Cameraman at Q1 in 67,750 cycles and matched 7,419 reference words. This is separate from timing closure for the full UART system.
- The first 100 MHz system build had −2.136 ns of setup slack on an IDCT path. Registered DSP partial products and an adder tree shortened that path. A subsequent BRAM-to-VGA path was addressed with an extra capture register.
- The final full UART build met setup and hold timing at 100 MHz. It used 10,746 LUTs, 20,092 registers, 108 BRAM tiles, and 113 DSPs. Routed WNS was +0.063 ns, WHS was +0.010 ns, and TNS was 0.000 ns.

## Power and performance

The routed Vivado estimate was 2.272 W on-chip, with 2.098 W dynamic and 0.175 W device static. Estimated junction temperature was 51.2 °C at 25 °C ambient. Vivado marked the estimate low confidence and listed no simulation activity file.

Compression took about 0.68 ms per frame. Natural-image reconstruction took 0.7–1.2 ms, versus about 1.67 ms for the synthetic noise case. At 115,200 baud, sending and returning a full frame took about 11.4 seconds. The comparison against an ARM software implementation remained pending.

The [rate–distortion CSV](../reports/rate_distortion.csv) includes both packed-token and 32-bit storage compression ratios. Detailed images can grow at high quality because each token has a fixed width. A production design could add entropy coding and replace UART with a higher-bandwidth host link.
