// ============================================================================
// bram_tdp : inferred true-dual-port block RAM, single clock
//   Port A : read/write, read-first, 1-cycle read latency
//   Port B : read only,                1-cycle read latency
// Used for the image, compressed-stream and reconstruction memories.
// Contents are zeroed at configuration (and in simulation); INIT_EN=1 then
// overlays INIT_FILE with $readmemh.
// ============================================================================
`timescale 1ns/1ps

module bram_tdp #(
    parameter AW        = 16,
    parameter DW        = 8,
    parameter INIT_EN   = 0,
    parameter INIT_FILE = "none.mem",
    parameter DEPTH     = (1 << AW)
)(
    input  wire          clk,
    // port A
    input  wire          a_we,
    input  wire [AW-1:0] a_addr,
    input  wire [DW-1:0] a_din,
    output reg  [DW-1:0] a_dout,
    // port B
    input  wire [AW-1:0] b_addr,
    output reg  [DW-1:0] b_dout
);
    (* ram_style = "block" *) reg [DW-1:0] mem [0:DEPTH-1];

    integer i;
    initial begin
        for (i = 0; i < DEPTH; i = i + 1) mem[i] = {DW{1'b0}};
        if (INIT_EN != 0) $readmemh(INIT_FILE, mem);
        a_dout = {DW{1'b0}};
        b_dout = {DW{1'b0}};
    end

    always @(posedge clk) begin
        if (a_we) mem[a_addr] <= a_din;
        a_dout <= mem[a_addr];
    end

    always @(posedge clk) begin
        b_dout <= mem[b_addr];
    end
endmodule
