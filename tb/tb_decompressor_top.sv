// tb_decompressor_top.sv -- full-image, bit-exact test of decompressor_top (R3).
//
//   +IMG=<name under vectors/full>  +Q=<0..3>   one image at one Q level
//   +LIST=full/quick.txt (or full/index.txt)    many runs, "image level" per line,
//            with a reset before each run (one simulation, one compile)
//   +B2B=1   two decompressions back to back without a reset
//
// The compressed BRAM is preloaded with the MODEL's words (so this tests the
// decompressor on its own) and answers reads one clock after en/addr, as the
// RTL expects.  Checks every pixel of the output image, done, and the error flag.
`timescale 1ns/1ps
module tb_decompressor_top;
`include "tb_common.svh"

localparam NPIX = 65536, DEPTH = 1 << 17;
logic [31:0] mem  [0:DEPTH-1];
logic [7:0]  expp [0:NPIX-1];

logic        start = 0;
wire         image_ready, busy, done, overflow, bram_en;
wire [16:0]  bram_addr;
logic [31:0] bram_dout = 0;
wire  [7:0]  image [0:255][0:255];

decompressor_top dut (.clk(clk), .rst(rst), .start(start), .image_ready(image_ready),
    .comp_bram_en(bram_en), .comp_bram_addr(bram_addr), .comp_bram_dout(bram_dout),
    .image(image), .busy(busy), .done(done), .overflow(overflow));

always @(posedge clk) if (bram_en) begin
    bram_dout <= mem[bram_addr];
    last_progress = cycle;
end

task automatic pulse_reset();
    rst <= 1'b1; repeat (5) @(posedge clk); rst <= 1'b0; @(posedge clk);
endtask

task automatic decompress_and_check(string words, string recon, string tag);
    integer t0, bad = 0;
    for (int a = 0; a < DEPTH; a++) mem[a] = 32'h0;
    $readmemh(vpath(words), mem);
    $readmemh(vpath(recon), expp);
    @(posedge clk); start <= 1;
    @(posedge clk); start <= 0;
    t0 = cycle; last_progress = cycle;
    `WAIT_DONE(done, 20000, "done")
    $display("  %s: done after %0d cycles = %0d us at 100 MHz", tag, cycle - t0, (cycle - t0) / 100);
    repeat (4) @(posedge clk);
    for (int i = 0; i < NPIX; i++) begin
        checked++;
        if (image[i / 256][i % 256] !== expp[i]) begin
            bad++; errors++;
            if (bad <= 8) $display("  MISMATCH %s pixel (x %0d, y %0d): expected %02h got %02h",
                                   tag, i % 256, i / 256, expp[i], image[i / 256][i % 256]);
        end
    end
    if (bad > 8) $display("  ... %0d of %0d pixels differ", bad, NPIX);
    if (overflow) begin $display("  %s: overflow/error flag raised", tag); errors++; end
endtask

task automatic run_one(string img, integer q);
    integer e0;
    e0 = errors;
    pulse_reset();
    decompress_and_check($sformatf("full/%s/q%0d/words.mem", img, q),
                         $sformatf("full/%s/q%0d/recon.mem", img, q), $sformatf("%s q%0d", img, q));
    $display("RUN %s q%0d %s", img, q, (errors == e0) ? "PASS" : "FAIL");
endtask

initial begin
    string img, list;
    integer q, b2b = 0, fd, nruns = 0;
    tb_init();
    void'($value$plusargs("B2B=%d", b2b));
    if (b2b) begin
        $display("tb_decompressor_top: back-to-back, two images, no reset");
        decompress_and_check("back_to_back/words1.mem", "back_to_back/recon1.mem", "image 1");
        decompress_and_check("back_to_back/words2.mem", "back_to_back/recon2.mem", "image 2");
    end else if ($value$plusargs("LIST=%s", list)) begin
        fd = $fopen(vpath(list), "r");
        if (fd == 0) begin $display("  cannot open %s", vpath(list)); errors++; end
        else begin
            $display("tb_decompressor_top: runs listed in %s", list);
            while ($fscanf(fd, "%s %d\n", img, q) == 2) begin
                run_one(img, q); nruns++;
            end
            $fclose(fd);
            $display("  %0d runs", nruns);
        end
    end else begin
        if (!$value$plusargs("IMG=%s", img)) img = "img_cameraman";
        if (!$value$plusargs("Q=%d", q)) q = 1;
        $display("tb_decompressor_top: %s, Q_level %0d", img, q);
        run_one(img, q);
    end
    tb_finish("tb_decompressor_top");
end
endmodule
