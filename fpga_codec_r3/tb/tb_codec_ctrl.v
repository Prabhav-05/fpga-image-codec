// ============================================================================
// tb_codec_ctrl : self-checking test of the control FSM
//   Behavioural mock of the datapath handshakes (no real codec modules):
//     - encode : 3 words per block, one blk_done every 20 clocks
//     - readback word at address a is {8'hA5, a[7:0]}
//     - decode : one pixel write per clock, pixel i = (7*i) mod 256
//   Tests: normal run + match LEDs, mismatch detection, auto-restart on a
//   quality change, start_req ignored while busy, and the timeout path.
// ============================================================================
`timescale 1ns/1ps

module tb_codec_ctrl;
    localparam W = 32, H = 32;
    localparam NBLK = (W/8)*(H/8);
    localparam NPIX = W*H;
    localparam WPB  = 3;                      // words per block in the mock

    reg clk = 1'b0;
    always #5 clk = ~clk;

    reg        rst = 1'b1;
    reg        start_req = 1'b0;
    reg [2:0]  q_cfg = 3'd0;
    reg        img_cfg = 1'b0;

    wire       dp_rst, enc_start, dec_start;
    wire [2:0] q_sel;
    wire       img_sel;
    reg        enc_blk_done = 1'b0;
    reg [16:0] enc_wr_ptr   = 17'd0;
    reg        enc_overflow = 1'b0;
    reg        pix_we = 1'b0;
    reg [7:0]  pix_data = 8'd0;
    wire       chk_active;
    wire [16:0] chk_addr;
    reg  [15:0] cmp_rdata = 16'd0;

    wire [2:0] state;
    wire busy, done, overflow, timeout, cmp_match, rec_match;
    wire [31:0] cyc_enc, cyc_dec, cs_cmp, cs_rec, ref_cs_cmp, ref_cs_rec, ref_nwords;
    wire [16:0] nwords;

    reg mock_stall = 1'b0;                    // 1 = datapath never answers

    codec_ctrl #(.W(W), .H(H), .TIMEOUT(5000), .AUTO_RESTART(1), .REF_EN(0)) dut (
        .clk(clk), .rst(rst),
        .start_req(start_req), .q_cfg(q_cfg), .img_cfg(img_cfg),
        .dp_rst(dp_rst), .enc_start(enc_start), .dec_start(dec_start),
        .q_sel(q_sel), .img_sel(img_sel),
        .enc_blk_done(enc_blk_done), .enc_wr_ptr(enc_wr_ptr),
        .enc_overflow(enc_overflow), .dec_overflow(1'b0), .pix_we(pix_we), .pix_data(pix_data),
        .chk_active(chk_active), .chk_addr(chk_addr), .cmp_rdata(cmp_rdata),
        .state_o(state), .busy(busy), .done(done), .overflow(overflow),
        .timeout(timeout), .cmp_match(cmp_match), .rec_match(rec_match),
        .cyc_enc(cyc_enc), .cyc_dec(cyc_dec), .nwords(nwords),
        .cs_cmp(cs_cmp), .cs_rec(cs_rec),
        .ref_cs_cmp(ref_cs_cmp), .ref_cs_rec(ref_cs_rec), .ref_nwords(ref_nwords));

    // ---------------- datapath mock ----------------
    integer enc_blk, enc_dly, dec_i;
    reg enc_run = 1'b0, dec_run = 1'b0;

    always @(posedge clk) begin
        enc_blk_done <= 1'b0;
        pix_we       <= 1'b0;
        cmp_rdata    <= {8'hA5, chk_addr[7:0]};       // 1-cycle BRAM latency

        if (dp_rst) begin enc_run <= 1'b0; dec_run <= 1'b0; end

        if (enc_start && !mock_stall) begin
            enc_run <= 1'b1; enc_blk <= 0; enc_dly <= 0;
        end
        if (enc_run) begin
            enc_dly <= enc_dly + 1;
            if (enc_dly == 19) begin
                enc_dly      <= 0;
                enc_blk      <= enc_blk + 1;
                enc_blk_done <= 1'b1;
                enc_wr_ptr   <= (enc_blk + 1) * WPB;
                if (enc_blk == NBLK - 1) enc_run <= 1'b0;
            end
        end

        if (dec_start && !mock_stall) begin dec_run <= 1'b1; dec_i <= 0; end
        if (dec_run) begin
            pix_we   <= 1'b1;
            pix_data <= (7 * dec_i) & 8'hFF;
            dec_i    <= dec_i + 1;
            if (dec_i == NPIX - 1) dec_run <= 1'b0;
        end
    end

    // ---------------- expected values ----------------
    function [31:0] crc8f;
        input [31:0] c; input [7:0] d;
        integer i; reg [31:0] x;
        begin
            x = c;
            for (i = 0; i < 8; i = i + 1)
                x = (x[0] ^ d[i]) ? ((x >> 1) ^ 32'hEDB88320) : (x >> 1);
            crc8f = x;
        end
    endfunction
    function [31:0] crc16f;
        input [31:0] c; input [15:0] d;
        integer i; reg [31:0] x;
        begin
            x = c;
            for (i = 0; i < 16; i = i + 1)
                x = (x[0] ^ d[i]) ? ((x >> 1) ^ 32'hEDB88320) : (x >> 1);
            crc16f = x;
        end
    endfunction

    reg [31:0] exp_cmp, exp_rec, xc, xr;
    integer k;
    task compute_expected;
        begin
            xc = 32'hFFFFFFFF;
            for (k = 0; k < NBLK*WPB; k = k + 1)
                xc = crc16f(xc, {8'hA5, k[7:0]});
            exp_cmp = ~xc;
            xr = 32'hFFFFFFFF;
            for (k = 0; k < NPIX; k = k + 1)
                xr = crc8f(xr, (7*k) & 32'hFF);
            exp_rec = ~xr;
        end
    endtask

    integer errors = 0;
    task check;
        input cond; input [8*40-1:0] msg;
        begin
            if (!cond) begin
                errors = errors + 1;
                $display("FAIL  %0s  (t=%0t)", msg, $time);
            end else $display("ok    %0s", msg);
        end
    endtask

    task wait_done;
        integer guard;
        begin
            guard = 0;
            repeat (4) @(posedge clk);        // let a pending start leave DONE/ERR
            while (!done && state != 3'd6 && guard < 100000) begin
                @(posedge clk); guard = guard + 1;
            end
        end
    endtask

    task pulse_start;
        begin
            @(posedge clk); start_req <= 1'b1;
            @(posedge clk); start_req <= 1'b0;
        end
    endtask

    initial begin
        compute_expected;
        repeat (5) @(posedge clk);
        rst <= 1'b0;
        repeat (5) @(posedge clk);
        check(state == 3'd0 && !busy && !done, "idle after reset");

        // ---- run 1: img 1, quality 3, reference programmed to match ----
        q_cfg <= 3'd3; img_cfg <= 1'b1;
        repeat (3) @(posedge clk);
        check(state == 3'd0, "no auto start before first run");
        dut.ref_mem[{1'b1, 3'd3, 2'd0}] = exp_cmp;
        dut.ref_mem[{1'b1, 3'd3, 2'd1}] = exp_rec;
        dut.ref_mem[{1'b1, 3'd3, 2'd2}] = NBLK*WPB;
        pulse_start;
        repeat (3) @(posedge clk);
        check(busy, "busy after start");
        pulse_start;                                    // must be ignored
        wait_done;
        check(done && !busy, "done reached");
        check(nwords == NBLK*WPB, "nwords captured from rle_enc");
        check(cs_cmp == exp_cmp, "compressed checksum");
        check(cs_rec == exp_rec, "reconstruction checksum");
        check(cmp_match && rec_match, "match flags set");
        check(q_sel == 3'd3 && img_sel == 1'b1, "config latched");
        check(cyc_enc >= NBLK*20 && cyc_enc < NBLK*20 + 40, "encode cycle count");
        check(cyc_dec >= NPIX && cyc_dec < NPIX + 40, "decode cycle count");
        $display("      cyc_enc=%0d cyc_dec=%0d nwords=%0d", cyc_enc, cyc_dec, nwords);

        // ---- run 2: quality change -> auto restart, no reference -> mismatch ----
        q_cfg <= 3'd5;
        repeat (4) @(posedge clk);
        check(busy && !done, "auto restart on quality change");
        wait_done;
        check(done, "second run done");
        check(cs_cmp == exp_cmp && cs_rec == exp_rec, "checksums reproducible");
        check(!cmp_match && !rec_match, "no match without reference");

        // ---- run 3: config change mid-run aborts and restarts ----
        pulse_start;
        repeat (200) @(posedge clk);
        check(busy, "running");
        q_cfg <= 3'd6;
        repeat (4) @(posedge clk);
        check(q_sel == 3'd6, "mid-run restart latches new config");
        wait_done;
        check(done, "restarted run completes");

        // ---- run 4: datapath stalls -> timeout -> ERR ----
        mock_stall = 1'b1;
        pulse_start;
        wait_done;
        check(state == 3'd6 && timeout && !done && !busy, "timeout -> ERR");
        mock_stall = 1'b0;
        pulse_start;                                    // ERR allows restart
        wait_done;
        check(done && !timeout, "recovers from ERR");

        // ---- run 5: overflow flag ----
        pulse_start;
        repeat (100) @(posedge clk);
        enc_overflow <= 1'b1;
        @(posedge clk); enc_overflow <= 1'b0;
        repeat (3) @(posedge clk);
        check(state == 3'd6 && overflow, "overflow -> ERR");

        if (errors == 0) $display("\nTB_CODEC_CTRL: PASS");
        else             $display("\nTB_CODEC_CTRL: FAIL (%0d errors)", errors);
        $finish;
    end

    initial begin
        #50_000_000;
        $display("TB_CODEC_CTRL: TIMEOUT");
        $finish;
    end
endmodule
