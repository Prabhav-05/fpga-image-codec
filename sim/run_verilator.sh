#!/usr/bin/env bash
# run_verilator.sh -- build and run the R4 testbenches against the team RTL.
#
#   ./run_verilator.sh                    # every module testbench + quick system set
#   ./run_verilator.sh dct2d_stream rle_encoder   # only some
#   ./run_verilator.sh compressor_top     # full-image runs (quick set)
#   FULL=all ./run_verilator.sh compressor_top decompressor_top   # all images x levels
#   RTL=../rtl_fixed ./run_verilator.sh   # test another copy of the RTL
#   GAP=0 STALL=0 ./run_verilator.sh      # no random gaps / backpressure
#
# Needs Verilator >= 5.026 (idct.sv uses non-blocking writes to an array in a
# for loop).  Set VERILATOR=/path/to/verilator to pick a specific build.
# Verilator 5.030 crashes (an internal error in Verilator, not a problem in
# the RTL) on  bank0[zigzag_addr(wr_index)] <= ...  in zigzag_rev.sv, so the
# script simulates a copy of the RTL in build/rtl_sim/ where that address is
# first put in a wire.  Behaviour is identical; the files in rtl/ are untouched.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(dirname "$HERE")"
VEC="${VEC:-$ROOT/vectors}"
RTL="${RTL:-$ROOT/rtl_fixed}"
TB="$ROOT/tb"
V="${VERILATOR:-verilator}"
GAP="${GAP:-20}"; STALL="${STALL:-30}"; SEED="${SEED:-1}"
BUILD="${BUILD:-$HERE/build}"
mkdir -p "$BUILD"

tests=("$@")
[ ${#tests[@]} -eq 0 ] && tests=(dct2d_stream quantizer zigzag rle_encoder rle_decoder
                                 zigzag_rev dequantizer idct2d_stream compressor_top decompressor_top)
fail=0; results=()

# simulation copy of the RTL (see the note at the top)
SIMRTL="$BUILD/rtl_sim"
rm -rf "$SIMRTL"; mkdir -p "$SIMRTL"; cp "$RTL"/*.sv "$SIMRTL"/
if grep -q 'bank0\[zigzag_addr(wr_index)\]' "$SIMRTL/zigzag_rev.sv" 2>/dev/null; then
    sed -i -e 's/bank0\[zigzag_addr(wr_index)\]/bank0[wr_zz_addr]/' \
           -e 's/bank1\[zigzag_addr(wr_index)\]/bank1[wr_zz_addr]/' \
           -e 's/^\(    wire write_fire = .*\)$/\1\n    wire [5:0] wr_zz_addr = zigzag_addr(wr_index);  \/\/ sim-only copy/' \
           "$SIMRTL/zigzag_rev.sv"
fi

build() {   # build <tb name>
    local name=$1 dir="$BUILD/$1"
    rm -rf "$dir"
    if ! "$V" --binary --timing -Wno-fatal -Wno-lint -Wno-style -O2 \
         --top-module "$name" -I"$TB" "$TB/$name.sv" "$SIMRTL"/*.sv \
         -Mdir "$dir" -o sim_exe > "$BUILD/$name.build.log" 2>&1; then
        tail -20 "$BUILD/$name.build.log"; return 1
    fi
}

run() {     # run <tb name> [plusargs...]
    local name=$1; shift
    local line tag="${1:-}" log
    tag="${tag//[^A-Za-z0-9]/_}"; log="$BUILD/$name${tag:+_$tag}.log"
    line=$("$BUILD/$name/sim_exe" +VEC="$VEC" +GAP="$GAP" +STALL="$STALL" +SEED="$SEED" "$@" 2>&1 \
           | tee "$log" | grep TB_RESULT)
    grep -E "^RUN " "$log" | sed 's/^/    /'
    [ -z "$line" ] && line="TB_RESULT $name FAIL (no result line, see $log)"
    echo "$line $*"; results+=("$line $*")
    [[ "$line" == *PASS* ]] || fail=1
}

for t in "${tests[@]}"; do
    name="tb_$t"
    build "$name" || { results+=("TB_RESULT $name FAIL (build error)"); fail=1; continue; }
    case "$t" in
    compressor_top|decompressor_top)
        if [ "${FULL:-quick}" = all ]; then list=full/index.txt; else list=full/quick.txt; fi
        run "$name" +LIST="$list"
        run "$name" +B2B=1 ;;
    *) run "$name" ;;
    esac
done

echo "-------------------------------------------------------------"
printf '%s\n' "${results[@]}"
[ $fail -eq 0 ] && echo "ALL TESTS PASSED" || echo "SOME TESTS FAILED"
exit $fail
