`timescale 1ns/1ps

// Run with run_dataflow.ps1, which stages two reference images and their
// golden compressed and reconstructed outputs in the simulator directory.
module tb_codec_dataflow;
    localparam PIXELS = 256 * 256;
    localparam MAX_WORDS = 66562;

    reg clk = 1'b0;
    always #5 clk = ~clk;

    reg rst = 1'b1;
    reg start_req = 1'b0;
    reg [2:0] q_cfg = 3'd0;
    reg img_cfg = 1'b0;
    reg [15:0] disp_addr = 16'd0;
    wire [7:0] disp_orig, disp_recon;
    wire busy, done, overflow, timeout;
    wire [16:0] nwords;

    codec_core #(.AUTO_RESTART(0), .REF_EN(0), .IMG_FILE("images.mem")) dut (
        .clk(clk), .rst(rst), .start_req(start_req), .q_cfg(q_cfg), .img_cfg(img_cfg),
        .disp_addr(disp_addr), .disp_orig(disp_orig), .disp_recon(disp_recon),
        .busy(busy), .done(done), .overflow(overflow), .timeout(timeout),
        .nwords(nwords)
    );

    reg [7:0] input_images [0:2*PIXELS-1];
    reg [31:0] expected_count [0:0];
    reg [31:0] expected_words [0:MAX_WORDS-1];
    reg [7:0] expected_pixels [0:PIXELS-1];
    integer words_written, pixels_written;
    wire [15:0] block_index = pixels_written[15:0];
    wire [15:0] expected_pixel_addr = {block_index[15:11], block_index[5:3],
                                       block_index[10:6], block_index[2:0]};
    reg checking = 1'b0;

    // Observe the actual BRAM write ports. Check sequential word addresses
    // and the block-to-raster pixel address permutation as well as the data.
    always @(posedge clk) begin
        if (checking && dut.cmp_we) begin
            if (words_written >= expected_count[0] ||
                dut.cmp_waddr !== words_written[16:0] ||
                dut.cmp_wdata !== expected_words[words_written])
                $fatal(1, "image %0d Q%0d compressed word %0d: address=%0d got=%08h expected=%08h",
                       img_cfg, q_cfg, words_written, dut.cmp_waddr,
                       dut.cmp_wdata, expected_words[words_written]);
            words_written = words_written + 1;
        end
        if (checking && dut.pix_we) begin
            if (pixels_written >= PIXELS || dut.pix_addr !== expected_pixel_addr ||
                dut.pix_data !== expected_pixels[expected_pixel_addr])
                $fatal(1, "image %0d Q%0d pixel %0d: address=%0d expected address=%0d got=%02h expected=%02h",
                       img_cfg, q_cfg, pixels_written, dut.pix_addr, expected_pixel_addr,
                       dut.pix_data, expected_pixels[expected_pixel_addr]);
            pixels_written = pixels_written + 1;
        end
    end

    task run_image(input integer image, input integer quality);
        // A packed filename works with older XSim releases.
        reg [8*128-1:0] filename;
        integer addr;
        begin
            img_cfg = image[0];
            q_cfg = quality[2:0];
            expected_count[0] = 0;
            $sformat(filename, "expected/image%0d/q%0d/n_words.mem", image, quality);
            $readmemh(filename, expected_count);
            if (expected_count[0] < 2 || expected_count[0] > MAX_WORDS)
                $fatal(1, "Invalid word count in %0s", filename);
            $sformat(filename, "expected/image%0d/q%0d/words.mem", image, quality);
            $readmemh(filename, expected_words, 0, expected_count[0] - 1);
            $sformat(filename, "expected/image%0d/q%0d/recon.mem", image, quality);
            $readmemh(filename, expected_pixels);

            words_written = 0;
            pixels_written = 0;
            checking = 1'b1;
            start_req = 1'b1;
            @(negedge clk);
            start_req = 1'b0;
            if (busy !== 1'b1)
                $fatal(1, "Codec did not accept start");
            while (busy === 1'b1)
                @(negedge clk);
            checking = 1'b0;

            if ({done, overflow, timeout} !== 3'b100 ||
                nwords !== expected_count[0][16:0] ||
                words_written != expected_count[0] || pixels_written != PIXELS)
                $fatal(1, "image %0d Q%0d failed: done=%b overflow=%b timeout=%b words=%0d/%0d expected=%0d pixels=%0d",
                       image, quality, done, overflow, timeout, nwords, words_written,
                       expected_count[0], pixels_written);

            for (addr = 0; addr < words_written; addr = addr + 1)
                if (dut.u_cmp.mem[addr] !== expected_words[addr])
                    $fatal(1, "image %0d Q%0d compressed BRAM mismatch at address %0d",
                           image, quality, addr);

            // Read both image BRAMs through the same synchronous ports used by VGA.
            for (addr = 0; addr < PIXELS; addr = addr + 1) begin
                disp_addr = addr[15:0];
                @(negedge clk);
                if (disp_orig !== input_images[image*PIXELS + addr] ||
                    disp_recon !== expected_pixels[addr])
                    $fatal(1, "image %0d Q%0d display readback mismatch at address %0d",
                           image, quality, addr);
            end
            $display("PASS image=%0d Q%0d words=%0d pixels=%0d",
                     image, quality, words_written, pixels_written);
        end
    endtask

    integer image, quality;
    initial begin
        $readmemh("images.mem", input_images);
        repeat (5) @(negedge clk);
        rst = 1'b0;
        for (image = 0; image < 2; image = image + 1)
            for (quality = 0; quality < 4; quality = quality + 1)
                run_image(image, quality);
        $display("TB_CODEC_DATAFLOW: PASS (8 image/quality combinations)");
        $finish;
    end

    initial begin
        #50000000;
        $fatal(1, "Dataflow test timed out: image=%0d Q%0d", img_cfg, q_cfg);
    end
endmodule
