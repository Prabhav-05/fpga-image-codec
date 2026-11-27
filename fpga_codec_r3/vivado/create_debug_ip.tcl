# ============================================================================
# create_debug_ip.tcl : generate the ILA and VIO used when USE_DEBUG_CORES is
# defined.  Run inside an open Vivado project (Tcl console):
#     source vivado/create_debug_ip.tcl
# Probe widths must match rtl/codec_core.v (ILA) and rtl/codec_top.v (VIO).
# Property names are for recent Vivado releases (ILA 6.x / VIO 3.x); if one is
# rejected, open the IP in the GUI once and compare.
# ============================================================================

# ---- ILA: 100 MHz, 2048 samples, 6 probes ----
create_ip -name ila -vendor xilinx.com -library ip -module_name ila_codec
set_property -dict [list \
    CONFIG.C_NUM_OF_PROBES {6} \
    CONFIG.C_DATA_DEPTH    {2048} \
    CONFIG.C_PROBE0_WIDTH  {3}  \
    CONFIG.C_PROBE1_WIDTH  {24} \
    CONFIG.C_PROBE2_WIDTH  {32} \
    CONFIG.C_PROBE3_WIDTH  {25} \
    CONFIG.C_PROBE4_WIDTH  {50} \
    CONFIG.C_PROBE5_WIDTH  {6}  \
] [get_ips ila_codec]

# ---- VIO: 8 inputs (statistics), 2 outputs (start pulse, config override) ----
create_ip -name vio -vendor xilinx.com -library ip -module_name vio_codec
set_property -dict [list \
    CONFIG.C_NUM_PROBE_IN   {8} \
    CONFIG.C_NUM_PROBE_OUT  {2} \
    CONFIG.C_PROBE_IN0_WIDTH {32} \
    CONFIG.C_PROBE_IN1_WIDTH {32} \
    CONFIG.C_PROBE_IN2_WIDTH {17} \
    CONFIG.C_PROBE_IN3_WIDTH {32} \
    CONFIG.C_PROBE_IN4_WIDTH {32} \
    CONFIG.C_PROBE_IN5_WIDTH {32} \
    CONFIG.C_PROBE_IN6_WIDTH {32} \
    CONFIG.C_PROBE_IN7_WIDTH {8}  \
    CONFIG.C_PROBE_OUT0_WIDTH {1} \
    CONFIG.C_PROBE_OUT1_WIDTH {5} \
] [get_ips vio_codec]

generate_target all [get_ips {ila_codec vio_codec}]
puts "ILA/VIO generated. Add  -verilog_define USE_DEBUG_CORES  (Settings > Verilog options)."
