// ============================================================================
// vga_display : 640x480 @ ~60 Hz VGA from the 100 MHz clock (25 MHz pixel enable)
//
//   Two IMG_W x IMG_H gray panes + a status bar underneath.
//   Both memories are read with the SAME pane-local address (pane_addr), so
//   the right pane can show reconstructed or |orig - recon| from one address.
//
//   mode (SW[5:4])   left pane     right pane
//     00             original      reconstructed
//     01             original      |error| x 4
//     10             original      |error| x 16
//     11             original      |error| x 64
//
//   Status bar: one quality meter centred under the panes. Four segments,
//               one per quality level; segments 0..q_sel are lit, so Q0
//               (coarsest) lights one segment and Q3 (finest) all four.
//
//   Timing: counters advance on pix_en (every 4th clock) and are stable for 4
//   clocks.  BRAM data (1 clk) -> BRAM capture register (1 clk, PIXEL_DIV>=4)
//   -> stage-B register (1 clk) -> output register loaded on pix_en, so every
//   output (colour, hs, vs) refers to the same pixel.
// ============================================================================
`timescale 1ns/1ps

module vga_display #(
    parameter IMG_W = 256,
    parameter IMG_H = 256,
    parameter AW    = 16,           // = log2(IMG_W*IMG_H)
    parameter GAP   = 32,           // pixels between the two panes
    parameter PIXEL_DIV = 4         // input clocks per 25 MHz pixel
)(
    input  wire          clk,
    input  wire          rst,

    // controls / status (same clock domain)
    input  wire [1:0]    mode,
    input  wire [2:0]    q_sel,         // quality level 0..3 (bit 2 unused)

    // image memories (1-cycle read latency), shared pane-local address
    output wire [AW-1:0] pane_addr,
    input  wire [7:0]    pix_orig,
    input  wire [7:0]    pix_recon,

    // VGA port (4 bits per channel)
    output reg  [3:0]    vga_r,
    output reg  [3:0]    vga_g,
    output reg  [3:0]    vga_b,
    output reg           vga_hs,
    output reg           vga_vs
);
    // ---------------- timing constants ----------------
    localparam H_ACTIVE = 640, H_FP = 16, H_SYNC = 96, H_BP = 48, H_TOTAL = 800;
    localparam V_ACTIVE = 480, V_FP = 10, V_SYNC = 2,  V_BP = 33, V_TOTAL = 525;

    localparam XL0     = (H_ACTIVE - 2*IMG_W - GAP) / 2;
    localparam XR0     = XL0 + IMG_W + GAP;
    localparam Y0      = (V_ACTIVE - IMG_H) / 2;
    localparam SB_Y0   = Y0 + IMG_H + 16;
    localparam SB_H    = 16;
    localparam QSEG_PITCH = 64;                     // segment + gap
    localparam QSEG_W  = 56;
    localparam QBAR_W  = 4 * QSEG_PITCH - (QSEG_PITCH - QSEG_W);
    localparam QBAR_X0 = (H_ACTIVE - QBAR_W) / 2;
    localparam [11:0] Q_ON  = 12'h4AF;              // lit segment
    localparam [11:0] Q_OFF = 12'h333;              // unlit segment

    // ---------------- pixel enable and raster counters ----------------
    reg [1:0] ph;
    reg [9:0] h, v;
    wire pix_en = (ph == PIXEL_DIV - 1);

    always @(posedge clk) begin
        if (rst) begin
            ph <= 2'd0;
            h  <= 10'd0;
            v  <= 10'd0;
        end else begin
            ph <= pix_en ? 2'd0 : ph + 2'd1;
            if (pix_en) begin
                if (h == H_TOTAL - 1) begin
                    h <= 10'd0;
                    v <= (v == V_TOTAL - 1) ? 10'd0 : v + 10'd1;
                end else begin
                    h <= h + 10'd1;
                end
            end
        end
    end

    // ---------------- regions ----------------
    wire in_y  = (v >= Y0) && (v < Y0 + IMG_H);
    wire in_l  = in_y && (h >= XL0) && (h < XL0 + IMG_W);
    wire in_r  = in_y && (h >= XR0) && (h < XR0 + IMG_W);

    wire [9:0] x_loc = (h >= XR0) ? (h - XR0) : (h - XL0);
    wire [9:0] y_loc = v - Y0;
    assign pane_addr = y_loc * IMG_W + x_loc;

    // ---------------- stage B: pane contents ----------------
    // At PIXEL_DIV >= 4 the BRAM outputs are first captured in fabric
    // registers (stage A2). The BRAM clock-to-out (cascaded RAMB36) plus its
    // route then no longer shares a 10 ns cycle with the |error| arithmetic.
    // Counters are stable for 4 clocks: BRAM (1) -> A2 (1) -> B (1) -> output
    // on pix_en, so the colour still refers to the same pixel as hs/vs.
    wire [7:0] src_orig, src_recon;
    generate
        if (PIXEL_DIV >= 4) begin : CAPTURE_BRAM
            reg [7:0] orig_q, recon_q;
            always @(posedge clk) begin
                orig_q  <= pix_orig;
                recon_q <= pix_recon;
            end
            assign src_orig  = orig_q;
            assign src_recon = recon_q;
        end else begin : DIRECT_BRAM
            assign src_orig  = pix_orig;
            assign src_recon = pix_recon;
        end
    endgenerate

    wire [7:0]  err_abs = (src_orig > src_recon) ? (src_orig - src_recon)
                                                 : (src_recon - src_orig);
    wire [2:0]  gsh     = (mode == 2'b01) ? 3'd2 : (mode == 2'b10) ? 3'd4 : 3'd6;
    wire [13:0] err_g   = {6'd0, err_abs} << gsh;
    wire [7:0]  err_sat = (err_g > 14'd255) ? 8'hFF : err_g[7:0];

    wire [7:0] left_pix, right_pix;
    generate
        if (PIXEL_DIV >= 3) begin : REGISTER_PANES
            reg [7:0] left_pixel, right_pixel;
            always @(posedge clk) begin
                left_pixel  <= src_orig;
                right_pixel <= (mode == 2'b00) ? src_recon : err_sat;
            end
            assign left_pix = left_pixel;
            assign right_pix = right_pixel;
        end else begin : DIRECT_PANES
            // At 50 MHz there is one clock between the BRAM address
            // changing and the next pixel output clock.
            assign left_pix = pix_orig;
            assign right_pix = (mode == 2'b00) ? pix_recon : err_sat;
        end
    endgenerate

    // ---------------- 4x4 ordered (Bayer) dither: 8 bit -> 4 bit ----------------
    function [3:0] bayer;
        input [3:0] idx;                    // {y[1:0], x[1:0]}
        begin
            case (idx)
                4'd0:  bayer = 4'd0;   4'd1:  bayer = 4'd8;
                4'd2:  bayer = 4'd2;   4'd3:  bayer = 4'd10;
                4'd4:  bayer = 4'd12;  4'd5:  bayer = 4'd4;
                4'd6:  bayer = 4'd14;  4'd7:  bayer = 4'd6;
                4'd8:  bayer = 4'd3;   4'd9:  bayer = 4'd11;
                4'd10: bayer = 4'd1;   4'd11: bayer = 4'd9;
                4'd12: bayer = 4'd15;  4'd13: bayer = 4'd7;
                4'd14: bayer = 4'd13;  default: bayer = 4'd5;
            endcase
        end
    endfunction

    // out = min(15, (pix + t) >> 4), t in 0..15: unbiased, i.e. mean(out) = pix/16
    wire [3:0] t    = bayer({v[1:0], h[1:0]});
    wire [8:0] lsum = {1'b0, left_pix}  + {5'd0, t};
    wire [8:0] rsum = {1'b0, right_pix} + {5'd0, t};
    wire [3:0] lq   = lsum[8] ? 4'hF : lsum[7:4];
    wire [3:0] rq   = rsum[8] ? 4'hF : rsum[7:4];

    // ---------------- status bar: quality meter ----------------
    wire       in_sb_y = (v >= SB_Y0) && (v < SB_Y0 + SB_H);
    wire       in_qbar = in_sb_y && (h >= QBAR_X0) && (h < QBAR_X0 + QBAR_W);
    wire [9:0] qb_off  = h - QBAR_X0;
    wire [1:0] q_seg   = qb_off[7:6];                // QSEG_PITCH = 64
    wire       q_body  = (qb_off[5:0] < QSEG_W);
    wire       q_lit   = (q_seg <= q_sel[1:0]);

    // ---------------- compose ----------------
    reg [11:0] px;
    always @* begin
        px = 12'h000;
        if (h < H_ACTIVE && v < V_ACTIVE) begin
            px = 12'h111;
            if (in_l)                       px = {lq, lq, lq};
            else if (in_r)                  px = {rq, rq, rq};
            else if (in_qbar && q_body)     px = q_lit ? Q_ON : Q_OFF;
        end
    end

    wire hs_n = ~((h >= H_ACTIVE + H_FP) && (h < H_ACTIVE + H_FP + H_SYNC));
    wire vs_n = ~((v >= V_ACTIVE + V_FP) && (v < V_ACTIVE + V_FP + V_SYNC));

    // ---------------- output registers (loaded on pix_en) ----------------
    always @(posedge clk) begin
        if (rst) begin
            vga_r  <= 4'd0;  vga_g <= 4'd0;  vga_b <= 4'd0;
            vga_hs <= 1'b1;  vga_vs <= 1'b1;
        end else if (pix_en) begin
            vga_r  <= px[11:8];
            vga_g  <= px[7:4];
            vga_b  <= px[3:0];
            vga_hs <= hs_n;
            vga_vs <= vs_n;
        end
    end
endmodule
