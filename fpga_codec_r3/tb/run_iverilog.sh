#!/bin/sh
# Controller and VGA unit tests with Icarus Verilog (-g2001).
# Run tb_codec_top in Vivado XSim for the complete SystemVerilog codec.
# Run from the repository root:  sh tb/run_iverilog.sh
set -e
mkdir -p /tmp/codec_sim
FLAGS="-g2001 -Wall -I rtl"

echo "== codec_ctrl ==";   iverilog $FLAGS -o /tmp/codec_sim/ctrl.vvp rtl/codec_ctrl.v tb/tb_codec_ctrl.v
vvp /tmp/codec_sim/ctrl.vvp | grep -E "FAIL|TB_"
echo "== vga_display =="; iverilog $FLAGS -o /tmp/codec_sim/vga.vvp  rtl/vga_display.v tb/tb_vga_display.v
vvp /tmp/codec_sim/vga.vvp  | grep -E "FAIL|TB_"
