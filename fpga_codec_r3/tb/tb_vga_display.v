// ============================================================================
// tb_vga_display : self-checking test of vga_display
//   * hsync/vsync period and pulse width (800x525 pixels)
//   * pane address alignment: orig(addr) = addr[7:0] (horizontal ramp), so the
//     dithered pixel at x_loc = 16k must be exactly k
//   * dither mean over a pane = value/16 (constant-136 image)
//   * error-map gain: |error| = 1 shows as 1 (x16) and 4 (x64)
//   * quality meter: 4 segments, segments 0..q_sel lit, gaps background
// ============================================================================
`timescale 1ns/1ps

module tb_vga_display #(parameter PIXEL_DIV = 4);
    localparam IW = 256, IH = 256, AW = 16;
    localparam XL0 = (640 - 2*IW - 32)/2;       // 48
    localparam XR0 = XL0 + IW + 32;             // 336
    localparam Y0  = (480 - IH)/2;              // 112
    localparam SBY = Y0 + IH + 16;              // 384
    localparam QX0 = (640 - (4*64 - 8)) / 2;    // 196: quality meter start

    reg clk = 1'b0;
    always #(20/PIXEL_DIV) clk = ~clk;
    reg rst = 1'b1;

    reg [1:0] mode = 2'b00;
    reg [2:0] q_sel = 3'd2;

    wire [AW-1:0] pane_addr;
    reg  [7:0] pix_orig, pix_recon;
    wire [3:0] vga_r, vga_g, vga_b;
    wire vga_hs, vga_vs;

    // image-pattern controls
    reg        flat136 = 1'b0;        // orig = 136 everywhere
    reg [7:0]  delta   = 8'd0;        // recon = orig + delta (255 -> 254)

    wire [7:0] orig_f = flat136 ? 8'd136 : pane_addr[7:0];
    always @(posedge clk) begin                        // 1-cycle BRAM latency
        pix_orig  <= orig_f;
        pix_recon <= (orig_f == 8'd255) ? 8'd254 : orig_f + delta;
    end

    vga_display #(.IMG_W(IW), .IMG_H(IH), .AW(AW), .PIXEL_DIV(PIXEL_DIV)) dut (
        .clk(clk), .rst(rst), .mode(mode), .q_sel(q_sel),
        .pane_addr(pane_addr), .pix_orig(pix_orig), .pix_recon(pix_recon),
        .vga_r(vga_r), .vga_g(vga_g), .vga_b(vga_b),
        .vga_hs(vga_hs), .vga_vs(vga_vs));

    integer errors = 0;
    integer qq;
    task check;
        input cond; input [8*48-1:0] msg;
        begin
            if (!cond) begin errors = errors + 1; $display("FAIL  %0s (t=%0t)", msg, $time); end
            else $display("ok    %0s", msg);
        end
    endtask

    // ---------------- sync timing ----------------
    integer cyc = 0;
    integer hs_fall_prev = -1, vs_fall_prev = -1, hs_rise = 0, vs_rise = 0;
    integer hs_period = 0, vs_period = 0, hs_width = 0, vs_width = 0;
    reg hs_d = 1'b1, vs_d = 1'b1;
    always @(posedge clk) begin
        cyc <= cyc + 1;
        hs_d <= vga_hs;  vs_d <= vga_vs;
        if (hs_d && !vga_hs) begin
            if (hs_fall_prev >= 0) hs_period <= cyc - hs_fall_prev;
            hs_fall_prev <= cyc;
        end
        if (!hs_d && vga_hs) hs_width <= cyc - hs_fall_prev;
        if (vs_d && !vga_vs) begin
            if (vs_fall_prev >= 0) vs_period <= cyc - vs_fall_prev;
            vs_fall_prev <= cyc;
        end
        if (!vs_d && vga_vs) vs_width <= cyc - vs_fall_prev;
    end

    // ---------------- pixel monitor ----------------
    // Output registers load on pix_en, so sampled at the next pix_en edge they
    // still hold the pixel of the counters sampled at the previous pix_en edge.
    integer ph_h = 0, ph_v = 0;
    reg     mon_en = 1'b0;                 // enable pixel checks
    integer ramp_bad = 0, ramp_n = 0;      // ramp alignment (left+right when delta=0)
    integer sum_l = 0, cnt_l = 0;          // dither mean of left pane
    integer gain_bad = 0, gain_n = 0, gain_exp = 0;
    integer sb_bad = 0, sb_n = 0;
    reg [11:0] colour;
    integer xl, xr, yy, k;

    always @(posedge clk) if (dut.pix_en) begin
        colour = {vga_r, vga_g, vga_b};
        if (mon_en) begin
            yy = ph_v - Y0;
            xl = ph_h - XL0;
            xr = ph_h - XR0;
            if (yy >= 0 && yy < IH) begin
                if (xl >= 0 && xl < IW) begin
                    sum_l = sum_l + vga_r;  cnt_l = cnt_l + 1;
                    if (!flat136 && (xl % 16) == 0) begin
                        ramp_n = ramp_n + 1;
                        if (vga_r !== xl/16) ramp_bad = ramp_bad + 1;
                    end
                end
                if (xr >= 0 && xr < IW) begin
                    if (!flat136 && delta == 0 && mode == 2'b00 && (xr % 16) == 0) begin
                        ramp_n = ramp_n + 1;
                        if (vga_r !== xr/16) ramp_bad = ramp_bad + 1;
                    end
                    if (delta == 8'd1 && mode != 2'b00 && !flat136) begin
                        gain_n = gain_n + 1;
                        if (vga_r !== gain_exp) gain_bad = gain_bad + 1;
                    end
                end
            end
            // quality meter: centre of each segment, one gap, and the area
            // where the old status boxes were (must now be background)
            if (ph_v == SBY + 4) begin
                for (k = 0; k < 4; k = k + 1)
                    if (ph_h == QX0 + k*64 + 28) begin
                        sb_n = sb_n + 1;
                        if (colour !== ((k <= q_sel) ? 12'h4AF : 12'h333)) sb_bad = sb_bad + 1;
                    end
                if (ph_h == QX0 + 60 || ph_h == QX0 - 4 || ph_h == QX0 + 4*64 - 4 ||
                    ph_h == XR0 + IW - 10) begin
                    sb_n = sb_n + 1;
                    if (colour !== 12'h111) sb_bad = sb_bad + 1;
                end
            end
        end
        ph_h = dut.h;
        ph_v = dut.v;
    end

    task run_frames;
        input integer n;
        begin
            repeat (n * 800 * 525 * PIXEL_DIV) @(posedge clk);
        end
    endtask

    task new_window;
        begin
            ramp_bad = 0; ramp_n = 0; sum_l = 0; cnt_l = 0;
            gain_bad = 0; gain_n = 0; sb_bad = 0; sb_n = 0;
        end
    endtask

    initial begin
        repeat (8) @(posedge clk);
        rst <= 1'b0;

        // two frames to settle, one to measure timing
        run_frames(2);
        check(hs_period == 800 * PIXEL_DIV,       "hsync period = 800 pixels");
        check(hs_width  == 96 * PIXEL_DIV,        "hsync width  = 96 pixels");
        check(vs_period == 800 * 525 * PIXEL_DIV, "vsync period = 525 lines");
        check(vs_width  == 800 * 2 * PIXEL_DIV,   "vsync width  = 2 lines");

        // --- mode 00, ramp image, delta = 0: original and recon identical
        new_window; mon_en = 1'b1; delta = 8'd0; mode = 2'b00;
        run_frames(1);
        check(ramp_n > 0 && ramp_bad == 0, "pane address / ramp alignment");
        $display("      ramp samples=%0d bad=%0d", ramp_n, ramp_bad);
        check(sb_n >= 6 && sb_bad == 0, "quality meter q_sel=2: 3 lit");
        mon_en = 1'b0;

        // --- dither mean of a constant-136 image: 136/16 = 8.5
        flat136 = 1'b1; repeat (50) @(posedge clk);
        run_frames(1);                      // flush frame
        new_window; mon_en = 1'b1;
        run_frames(1);
        mon_en = 1'b0;
        check(cnt_l == IW*IH && (2*sum_l == 17*cnt_l), "dither mean = pix/16 (8.5)");
        flat136 = 1'b0;

        // --- error map gain
        delta = 8'd1; mode = 2'b10; gain_exp = 1;
        run_frames(1); new_window; mon_en = 1'b1; run_frames(1); mon_en = 1'b0;
        check(gain_n == IW*IH && gain_bad == 0, "error x16: |e|=1 -> level 1");
        mode = 2'b11; gain_exp = 4;
        run_frames(1); new_window; mon_en = 1'b1; run_frames(1); mon_en = 1'b0;
        check(gain_n == IW*IH && gain_bad == 0, "error x64: |e|=1 -> level 4");

        // --- quality meter at every level
        for (qq = 0; qq < 4; qq = qq + 1) begin
            q_sel = qq; run_frames(1); new_window; mon_en = 1'b1; run_frames(1); mon_en = 1'b0;
            check(sb_n >= 6 && sb_bad == 0, "quality meter level lit up to q_sel");
            $display("      q_sel=%0d samples=%0d bad=%0d", qq, sb_n, sb_bad);
        end

        if (errors == 0) $display("\nTB_VGA_DISPLAY: PASS");
        else             $display("\nTB_VGA_DISPLAY: FAIL (%0d errors)", errors);
        $finish;
    end
endmodule
