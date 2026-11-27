#!/usr/bin/env bash
# run_xsim.sh -- run ONE R4 testbench in Vivado's simulator from a terminal,
# without a project (Linux after sourcing settings64.sh, or Git Bash on Windows
# with Vivado's bin folder on PATH).  To run everything, use run_vivado.tcl.
#
#   ./run_xsim.sh tb_dct2d_stream
#   ./run_xsim.sh tb_compressor_top +LIST=full/quick.txt     # 8 image/level runs
#   ./run_xsim.sh tb_compressor_top +LIST=full/index.txt     # all 60
#   ./run_xsim.sh tb_compressor_top +IMG=img_cameraman +Q=1
#   ./run_xsim.sh tb_compressor_top +B2B=1
#   RTL=../rtl_fixed ./run_xsim.sh tb_compressor_top     # test the fixed copy
set -eu
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(dirname "$HERE")"
TB="$ROOT/tb"
VEC="${VEC:-$ROOT/vectors}"
RTL="${RTL:-$ROOT/rtl_fixed}"
name="$1"; shift
mkdir -p "$HERE/xsim_build" && cd "$HERE/xsim_build"
xvlog -sv -i "$TB" "$TB/$name.sv" "$RTL"/*.sv
xelab -s "${name}_snap" "$name"
plus=""
for a in "$@"; do plus="$plus -testplusarg ${a#+}"; done
xsim "${name}_snap" -R -testplusarg "VEC=$VEC" $plus | tee "$name.log"
grep -E "^RUN |TB_RESULT|  MISMATCH" "$name.log"
