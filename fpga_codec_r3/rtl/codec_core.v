// Tier 1 codec controller, real streaming datapath and board memories.
`timescale 1ns/1ps
`include "codec_defs.vh"

module codec_core #(
    parameter W            = 256,          // power of two, multiple of 8
    parameter H            = 256,          // power of two, multiple of 8
    parameter AW           = 16,           // = log2(W*H)
    parameter IMG_FILE     = "images.mem",
    parameter REF_FILE     = "ref_checksums.mem",
    parameter REF_EN       = 1,
    parameter AUTO_RESTART = 1,
    parameter HOST_IMAGE   = 0,
    parameter TIMEOUT      = 2_000_000
)(
    input  wire          clk,
    input  wire          rst,

    // control
    input  wire          start_req,
    input  wire [2:0]    q_cfg,
    input  wire          img_cfg,

    // display read ports (shared pane-local address, 1-cycle latency)
    input  wire [AW-1:0] disp_addr,
    output wire [7:0]    disp_orig,
    output wire [7:0]    disp_recon,

    // status / statistics
    output wire [2:0]    q_sel,
    output wire          img_sel,
    output wire [2:0]    state,
    output wire          busy,
    output wire          done,
    output wire          overflow,
    output wire          timeout,
    output wire          cmp_match,
    output wire          rec_match,
    output wire [31:0]   cyc_enc,
    output wire [31:0]   cyc_dec,
    output wire [16:0]   nwords,
    output wire [31:0]   cs_cmp,
    output wire [31:0]   cs_rec,
    output wire [31:0]   ref_cs_cmp,
    output wire [31:0]   ref_cs_rec,
    output wire [31:0]   ref_nwords,

    // Host accesses the second image bank and reconstruction while idle.
    input  wire          host_img_we,
    input  wire [AW-1:0] host_addr,
    input  wire [7:0]    host_img_data,
    output wire [7:0]    host_rec_data
);
    localparam COMP_DEPTH = 66562;

    initial begin
        if (W != 256 || H != 256 || AW != 16)
            $error("Tier 1 codec requires a 256x256 image and AW=16");
    end

    wire dp_rst, enc_start, dec_start, enc_done, enc_ovf, dec_ovf;
    wire pix_we, chk_active;
    wire [7:0] pix_data;
    wire [16:0] chk_addr;
    wire [31:0] cmp_rdata;
    reg [16:0] enc_wr_ptr;

    codec_ctrl #(
        .W(W), .H(H), .TIMEOUT(TIMEOUT), .AUTO_RESTART(AUTO_RESTART),
        .CMP_WORD_WIDTH(32), .ENCODE_EVENTS(1),
        .REF_EN(REF_EN), .REF_FILE(REF_FILE)
    ) u_ctrl (
        .clk(clk), .rst(rst),
        .start_req(start_req), .q_cfg(q_cfg), .img_cfg(img_cfg),
        .dp_rst(dp_rst), .enc_start(enc_start), .dec_start(dec_start),
        .q_sel(q_sel), .img_sel(img_sel),
        .enc_blk_done(enc_done), .enc_wr_ptr(enc_wr_ptr),
        .enc_overflow(enc_ovf), .dec_overflow(dec_ovf), .pix_we(pix_we), .pix_data(pix_data),
        .chk_active(chk_active), .chk_addr(chk_addr), .cmp_rdata(cmp_rdata),
        .state_o(state), .busy(busy), .done(done), .overflow(overflow),
        .timeout(timeout), .cmp_match(cmp_match), .rec_match(rec_match),
        .cyc_enc(cyc_enc), .cyc_dec(cyc_dec), .nwords(nwords),
        .cs_cmp(cs_cmp), .cs_rec(cs_rec),
        .ref_cs_cmp(ref_cs_cmp), .ref_cs_rec(ref_cs_rec), .ref_nwords(ref_nwords));

    // ------------------------------------------------------------------
    // image BRAM (two preloaded images; MSB of the address = img_sel)
    // ------------------------------------------------------------------
    wire [AW-1:0] rd_addr;
    wire [7:0]    img_a_dout;

    wire upload = HOST_IMAGE && host_img_we && !busy && !rst;
    bram_tdp #(.AW(AW+1), .DW(8), .INIT_EN(!HOST_IMAGE), .INIT_FILE(IMG_FILE)) u_img (
        .clk(clk),
        .a_we(upload), .a_addr(upload ? {1'b1, host_addr} : {img_sel, rd_addr}),
        .a_din(host_img_data), .a_dout(img_a_dout),
        .b_addr({img_sel, disp_addr}), .b_dout(disp_orig));

    wire cmp_en;
    wire [3:0] cmp_byte_we;
    wire [16:0] cmp_waddr, dec_cmp_addr;
    wire [31:0] cmp_wdata;
    wire cmp_we = cmp_en && (&cmp_byte_we) && !dp_rst;
    wire [AW-1:0] pix_addr;

    compressor_bram #(.SYNC_IMAGE(1)) u_encoder (
        .clk(clk), .rst(dp_rst), .start(enc_start), .image_ready(),
        .Q_level(q_sel[1:0]), .pixel_addr(rd_addr), .pixel_data(img_a_dout),
        .comp_bram_en(cmp_en), .comp_bram_we(cmp_byte_we),
        .comp_bram_addr(cmp_waddr), .comp_bram_din(cmp_wdata),
        .busy(), .done(enc_done), .overflow(enc_ovf));

    always @(posedge clk) begin
        if (dp_rst) enc_wr_ptr <= 17'd0;
        else if (cmp_we) enc_wr_ptr <= cmp_waddr + 17'd1;
    end

    // Both consumers use a one-cycle synchronous BRAM read. Address zero
    // is harmless when the selected consumer is between read requests.
    bram_tdp #(.AW(17), .DW(32), .DEPTH(COMP_DEPTH)) u_cmp (
        .clk(clk),
        .a_we(cmp_we), .a_addr(cmp_waddr), .a_din(cmp_wdata), .a_dout(),
        .b_addr(chk_active ? chk_addr : dec_cmp_addr), .b_dout(cmp_rdata));

    decompressor_bram u_decoder (
        .clk(clk), .rst(dp_rst), .start(dec_start), .image_ready(),
        .comp_bram_en(), .comp_bram_addr(dec_cmp_addr),
        .comp_bram_dout(cmp_rdata), .pix_we(pix_we), .pix_addr(pix_addr),
        .pix_data(pix_data), .busy(), .done(), .overflow(dec_ovf));

    bram_tdp #(.AW(AW), .DW(8)) u_rec (
        .clk(clk),
        .a_we(pix_we), .a_addr((HOST_IMAGE && !busy) ? host_addr : pix_addr),
        .a_din(pix_data), .a_dout(host_rec_data),
        .b_addr(disp_addr), .b_dout(disp_recon));

    // ------------------------------------------------------------------
    // ILA taps (probe widths: see vivado/create_debug_ip.tcl)
    // ------------------------------------------------------------------
`ifdef USE_DEBUG_CORES
    ila_codec u_ila (
        .clk    (clk),
        .probe0 (state),                                   //  3
        .probe1 ({rd_addr, img_a_dout}),
        .probe2 (cmp_rdata),
        .probe3 ({pix_we, pix_addr, pix_data}),
        .probe4 ({cmp_we, cmp_waddr, cmp_wdata}),
        .probe5 ({enc_done, enc_ovf, dec_ovf, enc_start, dec_start, dp_rst})
    );
`endif

endmodule
