# Vivado 2017.2+: vivado -mode batch -source fpga_codec_r3/vivado/build_uart.tcl
# Use -tclargs prepare to generate and validate the hardware design only.
set root [file normalize [file dirname [info script]]/..]
set fast [expr {[lsearch -exact $argv 50mhz] < 0}]
set build [file join $root vivado [expr {$fast ? "uart_build_100" : "uart_build_50"}]]

proc implement_uart {build} {
    set_param general.maxThreads 4
    opt_design
    place_design
    set setup_path [get_timing_paths -delay_type max -max_paths 1]
    if {[llength $setup_path] && [get_property SLACK $setup_path] < 0} {
        phys_opt_design
    }
    route_design
    set setup_path [get_timing_paths -delay_type max -max_paths 1]
    if {[llength $setup_path] && [get_property SLACK $setup_path] < 0} {
        phys_opt_design -directive Explore
    }
    write_checkpoint -force $build/codec_uart_routed.dcp
    report_utilization -file $build/utilization.rpt
    report_route_status -file $build/route_status.rpt
    report_timing_summary -max_paths 10 -file $build/timing_routed.rpt
    foreach delay_type {max min} {
        set path [get_timing_paths -delay_type $delay_type -max_paths 1]
        if {[llength $path] == 0 || [get_property SLACK $path] < 0} {
            error "UART build has not met routed timing. See $build/timing_routed.rpt."
        }
    }
    write_bitstream -force $build/codec_uart.bit
    if {[package vcompare [version -short] 2019.2] >= 0} {
        # Non-project flow: -include_bit cannot find the bitstream (no impl
        # run), and a failed attempt deletes the XSA. The firmware only needs
        # the hardware description; codec_uart.bit is programmed separately.
        write_hw_platform -fixed -force -file $build/codec_uart.xsa
    }
}

if {[lsearch -exact $argv route-only] >= 0} {
    cd $build
    open_checkpoint $build/codec_uart_synth.dcp
    implement_uart $build
    return
}

set_param general.maxThreads 1
create_project -force codec_uart $build -part xc7z020clg484-1
set boards [get_board_parts -quiet em.avnet.com:zed:part0:*]
if {[llength $boards] == 0} {
    error "Install the Avnet ZedBoard board files in Vivado before building."
}
set_property board_part [lindex $boards end] [current_project]

create_bd_design uart_ps
set ps [create_bd_cell -type ip -vlnv xilinx.com:ip:processing_system7:* ps7]
apply_bd_automation -rule xilinx.com:bd_rule:processing_system7 \
    -config {make_external "FIXED_IO, DDR" apply_board_preset "1"} $ps
set_property -dict [list CONFIG.PCW_USE_M_AXI_GP0 {1} \
    CONFIG.PCW_UART1_PERIPHERAL_ENABLE {1} CONFIG.PCW_UART1_UART1_IO {MIO 48 .. 49} \
    CONFIG.PCW_EN_RST0_PORT {1}] $ps

set bridge [create_bd_cell -type ip -vlnv xilinx.com:ip:axi_interconnect:* bridge]
set_property -dict {CONFIG.NUM_SI 1 CONFIG.NUM_MI 1} $bridge
set gpio [create_bd_cell -type ip -vlnv xilinx.com:ip:axi_gpio:* codec_mailbox]
set_property -dict {CONFIG.C_IS_DUAL 1 CONFIG.C_GPIO_WIDTH 32 CONFIG.C_GPIO2_WIDTH 32 \
    CONFIG.C_ALL_OUTPUTS 1 CONFIG.C_ALL_INPUTS_2 1 CONFIG.C_DOUT_DEFAULT 0x00000000} $gpio
set reset [create_bd_cell -type ip -vlnv xilinx.com:ip:proc_sys_reset:* reset]
# C_EXT_RESET_HIGH is read-only: Vivado derives it (active-low) from the
# FCLK_RESET0_N pin connected to ext_reset_in below.
set_property CONFIG.C_AUX_RESET_HIGH 1 $reset
set zero [create_bd_cell -type ip -vlnv xilinx.com:ip:xlconstant:* zero]
set_property CONFIG.CONST_VAL 0 $zero

set clk [create_bd_port -dir I -type clk codec_clk]
set_property CONFIG.FREQ_HZ [expr {$fast ? 100000000 : 50000000}] $clk
set clock_locked [create_bd_port -dir I clock_locked]
set command [create_bd_port -dir O -from 31 -to 0 command]
set reply [create_bd_port -dir I -from 31 -to 0 reply]
set codec_reset [create_bd_port -dir O -type rst codec_reset]

connect_bd_intf_net [get_bd_intf_pins ps7/M_AXI_GP0] [get_bd_intf_pins bridge/S00_AXI]
connect_bd_intf_net [get_bd_intf_pins bridge/M00_AXI] [get_bd_intf_pins codec_mailbox/S_AXI]
connect_bd_net $clk [get_bd_pins {ps7/M_AXI_GP0_ACLK bridge/ACLK bridge/S00_ACLK bridge/M00_ACLK codec_mailbox/s_axi_aclk reset/slowest_sync_clk}]
connect_bd_net [get_bd_pins ps7/FCLK_RESET0_N] [get_bd_pins reset/ext_reset_in]
connect_bd_net $clock_locked [get_bd_pins reset/dcm_locked]
connect_bd_net [get_bd_pins zero/dout] [get_bd_pins {reset/aux_reset_in reset/mb_debug_sys_rst}]
connect_bd_net [get_bd_pins reset/interconnect_aresetn] [get_bd_pins {bridge/ARESETN bridge/S00_ARESETN bridge/M00_ARESETN}]
connect_bd_net [get_bd_pins reset/peripheral_aresetn] [get_bd_pins codec_mailbox/s_axi_aresetn]
connect_bd_net [get_bd_pins reset/peripheral_reset] $codec_reset
connect_bd_net [get_bd_pins codec_mailbox/gpio_io_o] $command
connect_bd_net [get_bd_pins codec_mailbox/gpio2_io_i] $reply

assign_bd_address -offset 0x41200000 -range 0x00010000 \
    -target_address_space [get_bd_addr_spaces ps7/Data] [get_bd_addr_segs codec_mailbox/S_AXI/Reg]
validate_bd_design
save_bd_design
set bd [get_files uart_ps.bd]
set_property synth_checkpoint_mode None $bd
generate_target all $bd

add_files [glob $root/rtl/*.v $root/rtl/*.vh $root/../rtl_fixed/*.sv]
add_files [list $root/vivado/codec_uart_top.v]
add_files -fileset constrs_1 [list $root/constraints/zedboard_tier1.xdc]
set_property include_dirs [list $root/rtl] [current_fileset]
set_property top codec_uart_top [current_fileset]
if {$fast} {
    set_property verilog_define UART_100MHZ [current_fileset]
}
update_compile_order -fileset sources_1
if {[package vcompare [version -short] 2019.2] >= 0} {
    write_hw_platform -fixed -force -file $build/codec_uart.xsa
} else {
    write_hwdef -force -file $build/codec_uart.hdf
}

if {[lsearch -exact $argv prepare] < 0} {
    cd $build
    file mkdir [file join [pwd] .Xil Vivado-[pid]-[info hostname] realtime tmp]
    synth_design -top codec_uart_top -part xc7z020clg484-1
    write_checkpoint -force $build/codec_uart_synth.dcp
    implement_uart $build
}
