# ============================================================================
# build_tier1.tcl : rebuild the Tier-1 project from the repository
#   vivado -mode batch -source vivado/build_tier1.tcl -tclargs [debug]
# Requires data/images.mem and data/ref_checksums.mem (model/gen_board_refs.py).
# ============================================================================
set root [file normalize [file dirname [info script]]/..]
create_project -force codec_tier1 $root/vivado/codec_tier1 -part xc7z020clg484-1

add_files [glob $root/rtl/*.v $root/rtl/*.vh]
add_files [glob $root/../rtl_fixed/*.sv]
add_files -fileset constrs_1 $root/constraints/zedboard_tier1.xdc
add_files [list $root/data/images.mem $root/data/ref_checksums.mem]
set_property include_dirs [list $root/rtl] [current_fileset]
set_property top codec_top [current_fileset]

# $readmemh paths: point the parameters at the project copies
set_property generic "IMG_FILE=\"$root/data/images.mem\" REF_FILE=\"$root/data/ref_checksums.mem\"" [current_fileset]

if {[lsearch $argv debug] >= 0} {
    source $root/vivado/create_debug_ip.tcl
    set_property verilog_define {USE_DEBUG_CORES} [current_fileset]
}

launch_runs synth_1 -jobs 4
wait_on_run synth_1
launch_runs impl_1 -to_step write_bitstream -jobs 4
wait_on_run impl_1
open_run impl_1
report_utilization -file $root/vivado/utilization.rpt
report_timing_summary -file $root/vivado/timing.rpt
report_power -file $root/vivado/power.rpt
