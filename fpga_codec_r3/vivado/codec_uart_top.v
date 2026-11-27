`timescale 1ns/1ps

module codec_uart_top (
    input wire clk100,
    input wire btn_c,
    input wire btn_d,
    input wire [5:0] sw,
    output wire [7:0] led,
    output wire [3:0] vga_r, vga_g, vga_b,
    output wire vga_hs, vga_vs,
    inout wire [14:0] DDR_addr,
    inout wire [2:0] DDR_ba,
    inout wire DDR_cas_n, DDR_ck_n, DDR_ck_p, DDR_cke, DDR_cs_n,
    inout wire [3:0] DDR_dm,
    inout wire [31:0] DDR_dq,
    inout wire [3:0] DDR_dqs_n, DDR_dqs_p,
    inout wire DDR_odt, DDR_ras_n, DDR_reset_n, DDR_we_n,
    inout wire FIXED_IO_ddr_vrn, FIXED_IO_ddr_vrp,
    inout wire [53:0] FIXED_IO_mio,
    inout wire FIXED_IO_ps_clk, FIXED_IO_ps_porb, FIXED_IO_ps_srstb
);
    wire codec_clk, clock_locked;
`ifdef UART_100MHZ
    assign codec_clk = clk100;
    assign clock_locked = 1'b1;
    localparam PIXEL_DIV = 4;
`else
    // The board oscillator is 100 MHz. Generate 50 MHz for the codec and
    // the AXI mailbox while preserving the 25 MHz VGA pixel enable.
    wire feedback, feedback_global, clk50;
    MMCME2_BASE #(
        .CLKIN1_PERIOD(10.0), .DIVCLK_DIVIDE(1),
        .CLKFBOUT_MULT_F(10.0), .CLKOUT0_DIVIDE_F(20.0)
    ) u_mmcm (
        .CLKIN1(clk100), .CLKFBIN(feedback_global), .CLKFBOUT(feedback),
        .CLKOUT0(clk50), .LOCKED(clock_locked), .PWRDWN(1'b0), .RST(1'b0)
    );
    BUFG u_feedback (.I(feedback), .O(feedback_global));
    BUFG u_codec_clock (.I(clk50), .O(codec_clk));
    localparam PIXEL_DIV = 2;
`endif

    // ---------------- board controls ----------------
    //   BTNC     start: re-run the codec on the uploaded image
    //   BTND     reset (codec, mailbox and VGA; the ARM keeps running)
    //   SW[1:0]  quality 0..3 (restarts the codec after the first run)
    //   SW[5:4]  VGA right-pane mode
    // SW[3:2] are unused: images come from the PC over USB-UART.
    wire btnd_db, btnc_db;
    wire [1:0] mode, board_q;
    sync_debounce #(.WIDTH(6), .CYCLES(1_000_000)) u_db (
        .clk(codec_clk), .din({btn_d, btn_c, sw[5:4], sw[1:0]}),
        .dout({btnd_db, btnc_db, mode, board_q})
    );
    reg btnc_d = 1'b0;
    always @(posedge codec_clk) btnc_d <= btnc_db;
    wire board_start = btnc_db & ~btnc_d;

    wire [31:0] command, reply;
    wire ps_rst;
    wire rst = ps_rst | btnd_db;
    uart_ps u_ps (
        .DDR_addr(DDR_addr), .DDR_ba(DDR_ba), .DDR_cas_n(DDR_cas_n),
        .DDR_ck_n(DDR_ck_n), .DDR_ck_p(DDR_ck_p), .DDR_cke(DDR_cke),
        .DDR_cs_n(DDR_cs_n), .DDR_dm(DDR_dm), .DDR_dq(DDR_dq),
        .DDR_dqs_n(DDR_dqs_n), .DDR_dqs_p(DDR_dqs_p), .DDR_odt(DDR_odt),
        .DDR_ras_n(DDR_ras_n), .DDR_reset_n(DDR_reset_n), .DDR_we_n(DDR_we_n),
        .FIXED_IO_ddr_vrn(FIXED_IO_ddr_vrn), .FIXED_IO_ddr_vrp(FIXED_IO_ddr_vrp),
        .FIXED_IO_mio(FIXED_IO_mio), .FIXED_IO_ps_clk(FIXED_IO_ps_clk),
        .FIXED_IO_ps_porb(FIXED_IO_ps_porb), .FIXED_IO_ps_srstb(FIXED_IO_ps_srstb),
        .codec_clk(codec_clk), .clock_locked(clock_locked),
        .command(command), .reply(reply), .codec_reset(ps_rst)
    );

    wire [15:0] disp_addr;
    wire [7:0] disp_orig, disp_recon;
    wire [2:0] quality;
    wire busy, done, overflow, timeout;
    codec_uart_pl u_codec (
        .clk(codec_clk), .rst(rst), .command(command), .reply(reply),
        .board_start(board_start), .board_q(board_q),
        .disp_addr(disp_addr), .disp_orig(disp_orig), .disp_recon(disp_recon),
        .quality(quality), .busy(busy), .done(done), .overflow(overflow), .timeout(timeout)
    );

    // The status bar is a 4-segment quality meter.
    vga_display #(.PIXEL_DIV(PIXEL_DIV)) u_vga (
        .clk(codec_clk), .rst(rst), .mode(mode), .q_sel(quality),
        .pane_addr(disp_addr), .pix_orig(disp_orig), .pix_recon(disp_recon),
        .vga_r(vga_r), .vga_g(vga_g), .vga_b(vga_b), .vga_hs(vga_hs), .vga_vs(vga_vs)
    );

    // LEDs, same layout as the standalone build. LD3, LD4 and LD6 report the
    // on-chip reference-checksum check, which needs a preloaded image; uploaded
    // images are checked on the PC instead, so they stay off here.
    reg [26:0] heartbeat = 27'd0;
    always @(posedge codec_clk) heartbeat <= heartbeat + 27'd1;
    assign led = {heartbeat[26], 1'b0, timeout, 1'b0, 1'b0, overflow, done, busy};
endmodule
