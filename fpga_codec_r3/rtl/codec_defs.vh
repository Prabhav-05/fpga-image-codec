// ============================================================================
// codec_defs.vh : shared widths for the stream interfaces (frozen interface)
// Include with:  `include "codec_defs.vh"   (add rtl/ to the include path)
// ============================================================================
`ifndef CODEC_DEFS_VH
`define CODEC_DEFS_VH

`define PIX_W    8    // unsigned pixel, 0..255
`define SPIX_W   8    // level-shifted pixel (x - 128), signed -128..127
`define COEF_W   12   // DCT output / quantized / dequantized coefficient, signed
`define RPIX_W   10   // IDCT output before +128 and clamp, signed
`define WORD_W   16   // compressed-stream word
`define QSEL_W   3    // quality preset index (0..7 -> q = 5,10,20,30,50,70,85,95)

`endif
