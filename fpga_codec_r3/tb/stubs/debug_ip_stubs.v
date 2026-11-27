// ============================================================================
// debug_ip_stubs.v : SIMULATION-ONLY placeholders for the Vivado ILA / VIO IP
// Use together with  +define+USE_DEBUG_CORES  (xvlog -d USE_DEBUG_CORES) to
// check that the debug build elaborates.  In the Vivado project the real IP
// (vivado/create_debug_ip.tcl) replaces these.
// In simulation the VIO outputs can be forced hierarchically, e.g.
//   dut.u_vio.probe_out0 = 1'b1;   dut.u_vio.probe_out1 = {1'b1, 3'd5, 1'b1};
// ============================================================================
`timescale 1ns/1ps

module ila_codec (
    input wire clk,
    input wire [2:0]  probe0,
    input wire [23:0] probe1,
    input wire [31:0] probe2,
    input wire [24:0] probe3,
    input wire [49:0] probe4,
    input wire [5:0]  probe5
);
endmodule

module vio_codec (
    input  wire        clk,
    input  wire [31:0] probe_in0,
    input  wire [31:0] probe_in1,
    input  wire [16:0] probe_in2,
    input  wire [31:0] probe_in3,
    input  wire [31:0] probe_in4,
    input  wire [31:0] probe_in5,
    input  wire [31:0] probe_in6,
    input  wire [7:0]  probe_in7,
    output reg         probe_out0,
    output reg  [4:0]  probe_out1
);
    initial begin probe_out0 = 1'b0; probe_out1 = 5'd0; end
endmodule
