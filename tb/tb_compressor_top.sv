// tb_compressor_top.sv -- full-image, bit-exact test of compressor_top (R3).
//
//   +IMG=<name under vectors/full>  +Q=<0..3>   one image at one Q level
//   +LIST=full/quick.txt (or full/index.txt)    many runs, "image level" per line,
//            with a reset before each run (one simulation, one compile)
//   +B2B=1   two images back to back WITHOUT a reset in between
//            (board image 0 at level 1, then board image 1 at level 2)
//
// A BRAM model records every write.  Checks: every word written (header and
// tokens) equals the model, nothing is written past the last token, done
// pulses once, the overflow/error flag stays low.  Reports the run time.
`timescale 1ns/1ps
module tb_compressor_top;
`include "tb_common.svh"

localparam NPIX = 65536, DEPTH = 1 << 17;
logic [7:0]  pix   [0:NPIX-1];
logic [31:0] expw  [0:DEPTH-1];
logic [31:0] expw2 [0:DEPTH-1];
logic [31:0] mem   [0:DEPTH-1];
integer      wcount = 0, maxaddr = -1;

logic [7:0]  image [0:255][0:255];
logic        start = 0;
logic [1:0]  q_level = 0;
wire         image_ready, busy, done, overflow, bram_en;
wire [3:0]   bram_we;
wire [16:0]  bram_addr;
wire [31:0]  bram_din;

compressor_top dut (.clk(clk), .rst(rst), .image(image), .start(start),
    .image_ready(image_ready), .Q_level(q_level),
    .comp_bram_en(bram_en), .comp_bram_we(bram_we), .comp_bram_addr(bram_addr),
    .comp_bram_din(bram_din), .busy(busy), .done(done), .overflow(overflow));

always @(posedge clk) if (bram_en && bram_we == 4'hF) begin
    mem[bram_addr] <= bram_din;
    wcount++;
    if (int'(bram_addr) > maxaddr) maxaddr = int'(bram_addr);
    last_progress = cycle;
end

task automatic load_image(string rel);
    $readmemh(vpath(rel), pix);
    for (int r = 0; r < 256; r++)
        for (int c = 0; c < 256; c++)
            image[r][c] = pix[r * 256 + c];
endtask

task automatic pulse_reset();
    rst <= 1'b1; repeat (5) @(posedge clk); rst <= 1'b0; @(posedge clk);
endtask

// one compression: pulse start, wait for done, compare `nw` words with expw
task automatic compress_and_check(input logic [1:0] q, input integer nw, string tag);
    integer t0, bad = 0;
    wcount = 0; maxaddr = -1;
    for (int a = 0; a < nw + 4; a++) mem[a] = 32'hDEADBEEF;
    @(posedge clk); q_level <= q; start <= 1;
    @(posedge clk); start <= 0;
    t0 = cycle; last_progress = cycle;
    `WAIT_DONE(done, 20000, "done")
    $display("  %s: done after %0d cycles = %0d us at 100 MHz, %0d words written",
             tag, cycle - t0, (cycle - t0) / 100, wcount);
    repeat (4) @(posedge clk);
    for (int a = 0; a < nw; a++) begin
        checked++;
        if (mem[a] !== expw[a]) begin
            bad++; errors++;
            if (bad <= 8) $display("  MISMATCH %s word %0d: expected %08h got %08h", tag, a, expw[a], mem[a]);
        end
    end
    if (bad > 8) $display("  ... %0d of %0d words differ", bad, nw);
    if (maxaddr != nw - 1) begin
        $display("  %s: last address written %0d, expected %0d", tag, maxaddr, nw - 1); errors++;
    end
    if (overflow) begin $display("  %s: overflow/error flag raised", tag); errors++; end
endtask

// one image at one level, from vectors/full, after a reset
task automatic run_one(string img, integer q);
    integer nw, e0;
    e0 = errors;
    pulse_reset();
    load_image({"full/", img, "/image.mem"});
    $readmemh(vpath($sformatf("full/%s/q%0d/words.mem", img, q)), expw);
    nw = read_count($sformatf("full/%s/q%0d/n_words.mem", img, q));
    compress_and_check(q[1:0], nw, $sformatf("%s q%0d", img, q));
    $display("RUN %s q%0d %s", img, q, (errors == e0) ? "PASS" : "FAIL");
endtask

initial begin
    string img, list;
    integer q, nw, b2b = 0, fd, nruns = 0;
    tb_init();
    void'($value$plusargs("B2B=%d", b2b));
    if (b2b) begin
        load_image("back_to_back/image1.mem");
        $readmemh(vpath("back_to_back/words1.mem"), expw);
        nw = read_count("back_to_back/n_words1.mem");
        $display("tb_compressor_top: back-to-back, image 1 (Q 1) then image 2 (Q 2), no reset");
        compress_and_check(1, nw, "image 1");
        load_image("back_to_back/image2.mem");
        $readmemh(vpath("back_to_back/words2.mem"), expw);
        $readmemh(vpath("back_to_back/words2_carried.mem"), expw2);
        nw = read_count("back_to_back/n_words2.mem");
        compress_and_check(2, nw, "image 2");
        begin : diag
            integer same = 1;
            for (int a = 0; a < nw; a++) if (mem[a] !== expw2[a]) same = 0;
            if (same) $display("  note: image 2 matches the model with the DC predictor CARRIED OVER from image 1");
        end
    end else if ($value$plusargs("LIST=%s", list)) begin
        fd = $fopen(vpath(list), "r");
        if (fd == 0) begin $display("  cannot open %s", vpath(list)); errors++; end
        else begin
            $display("tb_compressor_top: runs listed in %s", list);
            while ($fscanf(fd, "%s %d\n", img, q) == 2) begin
                run_one(img, q); nruns++;
            end
            $fclose(fd);
            $display("  %0d runs", nruns);
        end
    end else begin
        if (!$value$plusargs("IMG=%s", img)) img = "img_cameraman";
        if (!$value$plusargs("Q=%d", q)) q = 1;
        $display("tb_compressor_top: %s, Q_level %0d", img, q);
        run_one(img, q);
    end
    tb_finish("tb_compressor_top");
end
endmodule
