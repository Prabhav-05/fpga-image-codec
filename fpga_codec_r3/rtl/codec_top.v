// ============================================================================
// codec_top : ZedBoard Tier-1 top level
//
//   clk100 (Y9) --> power-on/BTND reset, debounced buttons + switches
//                \-> codec_core  (controller + datapath + BRAMs)
//                \-> vga_display (reads image/recon BRAM port B)
//                \-> LEDs, optional VIO (define USE_DEBUG_CORES)
//
//   BTNC  start (pulse)            BTND  reset
//   SW[1:0] quality preset         SW[3] test image
//   SW[5:4] display mode           (changing SW[3] or SW[1:0] after the first run
//                                   restarts the codec automatically)
//   LD0 busy   LD1 done   LD2 overflow   LD3 compressed-stream checksum match
//   LD4 reconstruction checksum match   LD5 timeout   LD6 reference loaded
//   LD7 heartbeat
//
//   VIO (optional): probe_in  = statistics/checksums, probe_out = start pulse
//   and a configuration override so all 8 image/quality combinations can be
//   regression-tested from the Hardware Manager without touching the switches.
// ============================================================================
`timescale 1ns/1ps

module codec_top #(
    parameter W               = 256,
    parameter H               = 256,
    parameter AW              = 16,
    parameter DEBOUNCE_CYCLES = 1_000_000,       // 10 ms; use a small value in simulation
    parameter IMG_FILE        = "images.mem",
    parameter REF_FILE        = "ref_checksums.mem",
    parameter REF_EN          = 1
)(
    input  wire       clk100,
    input  wire       btn_c,
    input  wire       btn_d,
    input  wire [5:0] sw,
    output wire [7:0] led,
    output wire [3:0] vga_r,
    output wire [3:0] vga_g,
    output wire [3:0] vga_b,
    output wire       vga_hs,
    output wire       vga_vs
);
    wire clk = clk100;

    // ------------------------------------------------------------------
    // reset: power-on delay OR debounced BTND
    // ------------------------------------------------------------------
    reg [7:0] por_sr = 8'd0;
    always @(posedge clk) por_sr <= {por_sr[6:0], 1'b1};

    wire [5:0] sw_db;
    wire       start_db, rst_db;

    sync_debounce #(.WIDTH(8), .CYCLES(DEBOUNCE_CYCLES)) u_db (
        .clk(clk), .din({btn_d, btn_c, sw}), .dout({rst_db, start_db, sw_db}));

    wire rst = ~por_sr[7] | rst_db;

    reg start_d = 1'b0;
    always @(posedge clk) start_d <= start_db;
    wire start_btn = start_db & ~start_d;

    // ------------------------------------------------------------------
    // VIO (or tie-offs)
    // ------------------------------------------------------------------
    wire        vio_start, vio_cfg_en, vio_img;
    wire [2:0]  vio_q;

    wire [31:0] cyc_enc, cyc_dec, cs_cmp, cs_rec, ref_cs_cmp, ref_cs_rec, ref_nwords;
    wire [16:0] nwords;
    wire [2:0]  state, q_sel;
    wire        img_sel, busy, done, overflow, timeout, cmp_match, rec_match;

`ifdef USE_DEBUG_CORES
    wire [4:0] vio_o1;
    vio_codec u_vio (
        .clk        (clk),
        .probe_in0  (cyc_enc),
        .probe_in1  (cyc_dec),
        .probe_in2  (nwords),
        .probe_in3  (cs_cmp),
        .probe_in4  (cs_rec),
        .probe_in5  (ref_cs_cmp),
        .probe_in6  (ref_cs_rec),
        .probe_in7  ({state, done, overflow, timeout, cmp_match, rec_match}),  // 8
        .probe_out0 (vio_start),
        .probe_out1 (vio_o1)
    );
    assign vio_cfg_en = vio_o1[0];
    assign vio_q      = vio_o1[3:1];
    assign vio_img    = vio_o1[4];
`else
    assign vio_start  = 1'b0;
    assign vio_cfg_en = 1'b0;
    assign vio_q      = 3'd0;
    assign vio_img    = 1'b0;
`endif

    reg vio_start_d = 1'b0;
    always @(posedge clk) vio_start_d <= vio_start;
    wire vio_pulse = vio_start & ~vio_start_d;

    wire       start_req = start_btn | vio_pulse;
    wire [2:0] q_cfg     = {1'b0, (vio_cfg_en ? vio_q[1:0] : sw_db[1:0])};
    wire       img_cfg   = vio_cfg_en ? vio_img : sw_db[3];
    wire [1:0] disp_mode = sw_db[5:4];

    // ------------------------------------------------------------------
    // codec
    // ------------------------------------------------------------------
    wire [AW-1:0] pane_addr;
    wire [7:0]    disp_orig, disp_recon;

    codec_core #(
        .W(W), .H(H), .AW(AW),
        .IMG_FILE(IMG_FILE), .REF_FILE(REF_FILE), .REF_EN(REF_EN)
    ) u_core (
        .clk(clk), .rst(rst),
        .start_req(start_req), .q_cfg(q_cfg), .img_cfg(img_cfg),
        .disp_addr(pane_addr), .disp_orig(disp_orig), .disp_recon(disp_recon),
        .q_sel(q_sel), .img_sel(img_sel), .state(state),
        .busy(busy), .done(done), .overflow(overflow), .timeout(timeout),
        .cmp_match(cmp_match), .rec_match(rec_match),
        .cyc_enc(cyc_enc), .cyc_dec(cyc_dec), .nwords(nwords),
        .cs_cmp(cs_cmp), .cs_rec(cs_rec),
        .ref_cs_cmp(ref_cs_cmp), .ref_cs_rec(ref_cs_rec), .ref_nwords(ref_nwords));

    // ------------------------------------------------------------------
    // display
    // ------------------------------------------------------------------
    vga_display #(.IMG_W(W), .IMG_H(H), .AW(AW)) u_vga (
        .clk(clk), .rst(rst),
        .mode(disp_mode), .q_sel(q_sel),
        .pane_addr(pane_addr), .pix_orig(disp_orig), .pix_recon(disp_recon),
        .vga_r(vga_r), .vga_g(vga_g), .vga_b(vga_b),
        .vga_hs(vga_hs), .vga_vs(vga_vs));

    // ------------------------------------------------------------------
    // LEDs
    // ------------------------------------------------------------------
    reg [26:0] hb = 27'd0;
    always @(posedge clk) hb <= hb + 27'd1;

    assign led[0] = busy;
    assign led[1] = done;
    assign led[2] = overflow;
    assign led[3] = cmp_match;
    assign led[4] = rec_match;
    assign led[5] = timeout;
    assign led[6] = (ref_nwords != 32'd0);
    assign led[7] = hb[26];
endmodule
