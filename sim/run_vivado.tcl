# run_vivado.tcl -- run every R4 testbench in Vivado's simulator (xsim).
#
# From a terminal (Windows: the "Vivado 20xx Tcl Shell"; Linux: after sourcing
# settings64.sh), inside the sim folder:
#
#   vivado -mode batch -source run_vivado.tcl                         RTL as received, quick set
#   vivado -mode batch -source run_vivado.tcl -tclargs rtl_fixed      the fixed copy
#   vivado -mode batch -source run_vivado.tcl -tclargs rtl full       all 60 image x level runs
#   vivado -mode batch -source run_vivado.tcl -tclargs rtl quick tb_rle_encoder   one testbench
#
# From the Vivado GUI: Tcl Console ->
#   set argv {rtl_fixed}; source C:/path/to/r4_verif/sim/run_vivado.tcl
#
# Arguments (all optional, in this order):
#   1  rtl | rtl_fixed | <any folder of .sv files>         (default rtl_fixed)
#   2  quick | full     image list for the two system tests (default quick)
#   3  testbench names to run                               (default all 10)
#
# It creates a throw-away project in sim/vivado_proj/, adds the RTL as design
# sources and tb/*.sv as simulation sources, then for each testbench sets it
# as the simulation top, passes the plusargs, runs to $finish, and reads the
# TB_RESULT line from simulate.log.  A summary is printed at the end and
# written to sim/vivado_results.txt.
#
# The path to this folder must not contain spaces (xsim plusargs cannot be quoted).

set here  [file dirname [file normalize [info script]]]
set root  [file dirname $here]
if {![info exists argv]} { set argv {} }

set rtl_arg [expr {[llength $argv] > 0 ? [lindex $argv 0] : "rtl_fixed"}]
set which   [expr {[llength $argv] > 1 ? [lindex $argv 1] : "quick"}]
set only    [lrange $argv 2 end]

set rtl [file normalize [expr {[file pathtype $rtl_arg] eq "relative" ? "$root/$rtl_arg" : $rtl_arg}]]
set tb  "$root/tb"
set vec "$root/vectors"
set list [expr {$which eq "full" ? "full/index.txt" : "full/quick.txt"}]
set proj_dir "$here/vivado_proj"

if {[string first " " $root] >= 0} {
    puts "ERROR: the folder path '$root' contains a space; move r4_verif somewhere without spaces."
    return
}
if {![file exists "$vec/full/quick.txt"]} {
    puts "ERROR: no vectors in $vec -- run  python run_all.py  in the python folder first."
    return
}

# testbench -> list of plusarg sets (one simulation per set)
set tests {
    tb_dct2d_stream     {{}}
    tb_quantizer        {{}}
    tb_zigzag           {{}}
    tb_rle_encoder      {{}}
    tb_rle_decoder      {{}}
    tb_dequantizer      {{}}
    tb_zigzag_rev       {{}}
    tb_idct2d_stream    {{}}
    tb_compressor_top   {LIST B2B}
    tb_decompressor_top {LIST B2B}
}

puts "R4 xsim run:  RTL = $rtl,  image list = $list"

catch {close_sim -force -quiet}
catch {close_project -quiet}
create_project -force r4_sim $proj_dir -part xc7z020clg484-1
set_property target_language Verilog [current_project]
add_files -norecurse [glob $rtl/*.sv]
add_files -fileset sim_1 -norecurse [glob $tb/tb_*.sv]
set_property include_dirs [list $tb] [get_filesets sim_1]
set_property include_dirs [list $tb] [get_filesets sources_1]
set_property -name {xsim.simulate.runtime}         -value {all}   -objects [get_filesets sim_1]
set_property -name {xsim.simulate.log_all_signals} -value {false} -objects [get_filesets sim_1]
set_property -name {xsim.elaborate.debug_level}    -value {off}   -objects [get_filesets sim_1]
update_compile_order -fileset sources_1
update_compile_order -fileset sim_1

set results {}
set fail 0
set log "$proj_dir/r4_sim.sim/sim_1/behav/xsim/simulate.log"

foreach {name sets} $tests {
    if {[llength $only] > 0 && [lsearch -exact $only $name] < 0} { continue }
    foreach s $sets {
        set plus "-testplusarg VEC=$vec"
        switch -- $s {
            LIST    { append plus " -testplusarg LIST=$list" ; set tag "+LIST=$list" }
            B2B     { append plus " -testplusarg B2B=1"      ; set tag "+B2B=1" }
            default { set tag "" }
        }
        set_property top $name [get_filesets sim_1]
        set_property top_lib xil_defaultlib [get_filesets sim_1]
        set_property -name {xsim.simulate.xsim.more_options} -value $plus -objects [get_filesets sim_1]
        file delete -force $log
        puts "=== $name $tag"
        if {[catch {launch_simulation -simset sim_1 -mode behavioral} err]} {
            set line "TB_RESULT $name FAIL (compile/elaborate error: see vivado.log)"
            puts $err
        } else {
            catch {close_sim -force -quiet}
            set line "TB_RESULT $name FAIL (no result line, see $log)"
            if {[file exists $log]} {
                set fh [open $log r]
                foreach l [split [read $fh] "\n"] {
                    if {[string match "RUN *" $l] || [string match "*MISMATCH*" $l]} { puts "   $l" }
                    if {[string match "TB_RESULT *" $l]} { set line $l }
                }
                close $fh
            }
        }
        if {[string first " PASS " "$line "] < 0} { set fail 1 }
        lappend results "$line $tag"
        puts $line
    }
}

set out [open "$here/vivado_results.txt" w]
puts "-------------------------------------------------------------"
foreach r $results { puts $r; puts $out $r }
set verdict [expr {$fail ? "SOME TESTS FAILED" : "ALL TESTS PASSED"}]
puts $verdict; puts $out $verdict
close $out
close_project
