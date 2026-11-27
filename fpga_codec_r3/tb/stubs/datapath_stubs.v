// ============================================================================
// datapath_stubs.v : SIMULATION-ONLY stand-ins for the datapath modules
//
//   They carry the frozen port lists (see docs/integration_notes.md) and form
//   an IDENTITY codec: no DCT, no quantization, one 16-bit word per sample.
//   Reconstruction == original, so codec_core / codec_top can be simulated
//   end-to-end (BRAM muxing, read-back checksum, statistics, display) before
//   the real modules arrive.  Replace by deleting this file from the sources
//   and adding the real rtl/ modules with the same names and ports.
//
//   Contract highlights the real modules must keep:
//     * blk_reader  : out_* lags mem_addr by the BRAM latency (1 clk)
//     * rle_enc     : blk_done asserted >= 1 clk after the block's last cmp_we;
//                     wr_ptr = committed word count (after any ZRL roll-back)
//     * rle_dec     : decodes exactly NBLK blocks after `start`
//     * rst         : synchronous, active high, flushes the whole pipeline
// ============================================================================
`timescale 1ns/1ps
`include "codec_defs.vh"

// ---------------------------------------------------------------- blk_reader
module blk_reader #(parameter W = 256, parameter H = 256, parameter AW = 16) (
    input  wire                       clk,
    input  wire                       rst,
    input  wire                       start,
    output wire [AW-1:0]              mem_addr,
    input  wire [`PIX_W-1:0]          mem_data,
    output reg                        out_valid,
    output reg  signed [`SPIX_W-1:0]  out_data,
    output reg                        out_last
);
    function integer LG; input integer v;
        integer i; begin LG = 0; for (i = v - 1; i > 0; i = i >> 1) LG = LG + 1; end
    endfunction
    localparam BX = LG(W / 8);
    localparam BY = LG(H / 8);

    reg          run;
    reg [AW-1:0] cnt;
    wire [2:0]   c  = cnt[2:0];
    wire [2:0]   r  = cnt[5:3];
    wire [BX-1:0] bx = cnt[6 +: BX];
    wire [BY-1:0] by = cnt[6 + BX +: BY];
    assign mem_addr = {by, r, bx, c};

    reg v1, l1;
    always @(posedge clk) begin
        if (rst) begin
            run <= 1'b0; cnt <= {AW{1'b0}}; v1 <= 1'b0; l1 <= 1'b0;
            out_valid <= 1'b0; out_last <= 1'b0; out_data <= 0;
        end else begin
            if (start) begin run <= 1'b1; cnt <= {AW{1'b0}}; end
            else if (run) begin
                cnt <= cnt + 1'b1;
                if (cnt == W*H - 1) run <= 1'b0;
            end
            v1 <= run && !start;
            l1 <= (c == 3'd7) && (r == 3'd7);
            out_valid <= v1;
            out_last  <= v1 && l1;
            out_data  <= mem_data ^ 8'h80;          // x - 128
        end
    end
endmodule

// ------------------------------------------------- pass-through 12-bit stages
module dct2d (
    input  wire clk, input wire rst,
    input  wire in_valid, input wire signed [`SPIX_W-1:0] in_data, input wire in_last,
    output reg  out_valid, output reg signed [`COEF_W-1:0] out_data, output reg out_last);
    always @(posedge clk) begin
        out_valid <= !rst && in_valid;
        out_last  <= !rst && in_last;
        out_data  <= in_data;
    end
endmodule

module quantizer (
    input  wire clk, input wire rst, input wire [2:0] q_sel,
    input  wire in_valid, input wire signed [`COEF_W-1:0] in_data, input wire in_last,
    output reg  out_valid, output reg signed [`COEF_W-1:0] out_data, output reg out_last);
    always @(posedge clk) begin
        out_valid <= !rst && in_valid;
        out_last  <= !rst && in_last;
        out_data  <= in_data;
    end
endmodule

module zigzag (
    input  wire clk, input wire rst,
    input  wire in_valid, input wire signed [`COEF_W-1:0] in_data, input wire in_last,
    output reg  out_valid, output reg signed [`COEF_W-1:0] out_data, output reg out_last);
    always @(posedge clk) begin
        out_valid <= !rst && in_valid;
        out_last  <= !rst && in_last;
        out_data  <= in_data;
    end
endmodule

module izigzag (
    input  wire clk, input wire rst,
    input  wire in_valid, input wire signed [`COEF_W-1:0] in_data, input wire in_last,
    output reg  out_valid, output reg signed [`COEF_W-1:0] out_data, output reg out_last);
    always @(posedge clk) begin
        out_valid <= !rst && in_valid;
        out_last  <= !rst && in_last;
        out_data  <= in_data;
    end
endmodule

module dequantizer (
    input  wire clk, input wire rst, input wire [2:0] q_sel,
    input  wire in_valid, input wire signed [`COEF_W-1:0] in_data, input wire in_last,
    output reg  out_valid, output reg signed [`COEF_W-1:0] out_data, output reg out_last);
    always @(posedge clk) begin
        out_valid <= !rst && in_valid;
        out_last  <= !rst && in_last;
        out_data  <= in_data;
    end
endmodule

module idct2d (
    input  wire clk, input wire rst,
    input  wire in_valid, input wire signed [`COEF_W-1:0] in_data, input wire in_last,
    output reg  out_valid, output reg signed [`RPIX_W-1:0] out_data, output reg out_last);
    always @(posedge clk) begin
        out_valid <= !rst && in_valid;
        out_last  <= !rst && in_last;
        out_data  <= in_data[`RPIX_W-1:0];
    end
endmodule

// ------------------------------------------------------------------- rle_enc
// stub: one word per sample (always 64 words/block), word = {4'b0, coef[11:0]}
module rle_enc (
    input  wire clk, input wire rst,
    input  wire in_valid, input wire signed [`COEF_W-1:0] in_data, input wire in_last,
    output reg  cmp_we, output reg [15:0] cmp_addr, output reg [`WORD_W-1:0] cmp_data,
    output reg  blk_done, output wire [16:0] wr_ptr, output reg overflow);
    reg [16:0] ptr;
    reg        last_d;
    assign wr_ptr = ptr;
    always @(posedge clk) begin
        if (rst) begin
            ptr <= 17'd0; cmp_we <= 1'b0; blk_done <= 1'b0; last_d <= 1'b0;
            overflow <= 1'b0; cmp_addr <= 16'd0; cmp_data <= 16'd0;
        end else begin
            cmp_we   <= in_valid;
            cmp_addr <= ptr[15:0];
            cmp_data <= {4'd0, in_data};
            if (in_valid) ptr <= ptr + 17'd1;
            if (ptr == 17'd65536 && in_valid) overflow <= 1'b1;
            last_d   <= in_valid && in_last;      // block's last write issued now
            blk_done <= last_d;                   // asserted one clock after it
        end
    end
endmodule

// ------------------------------------------------------------------- rle_dec
module rle_dec #(parameter NBLK = 1024) (
    input  wire clk, input wire rst, input wire start,
    output reg  [15:0] cmp_addr, input wire [`WORD_W-1:0] cmp_data,
    output reg  out_valid, output reg signed [`COEF_W-1:0] out_data, output reg out_last);
    reg        run, v1;
    reg [5:0]  idx, idx1;
    reg [16:0] cnt;
    always @(posedge clk) begin
        if (rst) begin
            run <= 1'b0; v1 <= 1'b0; out_valid <= 1'b0; out_last <= 1'b0;
            cmp_addr <= 16'd0; cnt <= 17'd0; idx <= 6'd0; idx1 <= 6'd0; out_data <= 0;
        end else begin
            if (start) begin run <= 1'b1; cmp_addr <= 16'd0; cnt <= 17'd0; idx <= 6'd0; end
            else if (run) begin
                cmp_addr <= cmp_addr + 16'd1;
                cnt      <= cnt + 17'd1;
                idx      <= idx + 6'd1;
                if (cnt == NBLK*64 - 1) run <= 1'b0;
            end
            v1        <= run && !start;
            idx1      <= idx;
            out_valid <= v1;
            out_last  <= v1 && (idx1 == 6'd63);
            out_data  <= cmp_data[`COEF_W-1:0];
        end
    end
endmodule

// ------------------------------------------------------------------- pix_out
module pix_out #(parameter W = 256, parameter H = 256, parameter AW = 16) (
    input  wire clk, input wire rst,
    input  wire in_valid, input wire signed [`RPIX_W-1:0] in_data, input wire in_last,
    output reg  mem_we, output wire [AW-1:0] mem_addr, output reg [`PIX_W-1:0] mem_data);
    function integer LG; input integer v;
        integer i; begin LG = 0; for (i = v - 1; i > 0; i = i >> 1) LG = LG + 1; end
    endfunction
    localparam BX = LG(W / 8);
    localparam BY = LG(H / 8);

    reg [AW-1:0]  cnt;
    wire [2:0]    c  = cnt[2:0];
    wire [2:0]    r  = cnt[5:3];
    wire [BX-1:0] bx = cnt[6 +: BX];
    wire [BY-1:0] by = cnt[6 + BX +: BY];
    reg [AW-1:0]  a_r;
    assign mem_addr = a_r;

    wire signed [`RPIX_W:0] shifted = in_data + 11'sd128;
    always @(posedge clk) begin
        if (rst) begin
            cnt <= {AW{1'b0}}; mem_we <= 1'b0; mem_data <= 8'd0; a_r <= {AW{1'b0}};
        end else begin
            mem_we <= in_valid;
            a_r    <= {by, r, bx, c};
            mem_data <= shifted[`RPIX_W] ? 8'd0 : (shifted > 11'sd255) ? 8'd255 : shifted[7:0];
            if (in_valid) cnt <= cnt + 1'b1;
        end
    end
endmodule
