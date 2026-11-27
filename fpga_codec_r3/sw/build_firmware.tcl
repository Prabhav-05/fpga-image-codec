# Vitis 2020.1: xsct fpga_codec_r3/sw/build_firmware.tcl
# Optional argument: path to another Vivado build directory.
set source_dir [file dirname [file normalize [info script]]]
set build_dir [file normalize $source_dir/../vivado/uart_build_100]
if {$argc > 0} {
    set build_dir [file normalize [lindex $argv 0]]
}
set xsa [file join $build_dir codec_uart.xsa]
if {![file isfile $xsa]} {
    error "Build the Vivado hardware first. Missing $xsa"
}

# Generate the linker script and standalone BSP from the same hardware as
# the bitstream. Use HSI directly so the build can run without the Vitis IDE.
set workspace [file join $build_dir firmware-[pid]]
hsi::open_hw_design $xsa
hsi::generate_app -hw [hsi::current_hw_design] -proc ps7_cortexa9_0 \
    -os standalone -app hello_world -dir $workspace
file delete [file join $workspace helloworld.c]
file copy [file join $source_dir uart_codec.c] $workspace
if {$::tcl_platform(platform) eq "windows"} {
    set ::env(PATH) "[file join $::env(XILINX_VITIS) gnuwin bin];$::env(PATH)"
}
set launch_dir [pwd]
cd $workspace
set failed [catch {exec make EXEC=uart_codec.elf >@stdout 2>@stderr} result options]
cd $launch_dir
if {$failed} {
    return -options $options $result
}
file copy -force [file join $workspace uart_codec.elf] $build_dir
puts "Firmware: [file join $build_dir uart_codec.elf]"
