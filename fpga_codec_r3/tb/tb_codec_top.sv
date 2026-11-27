`timescale 1ns/1ps

module tb_codec_top #(
    parameter IMG_FILE = "images.mem",
    parameter REF_FILE = "ref_checksums.mem"
);
    reg clk100 = 1'b0;
    always #5 clk100 = ~clk100;

    reg btn_c = 1'b0;
    reg btn_d = 1'b0;
    reg [5:0] sw = 6'd0;
    wire [7:0] led;

    codec_top #(
        .DEBOUNCE_CYCLES(4), .IMG_FILE(IMG_FILE), .REF_FILE(REF_FILE)
    ) dut (
        .clk100(clk100), .btn_c(btn_c), .btn_d(btn_d), .sw(sw), .led(led),
        .vga_r(), .vga_g(), .vga_b(), .vga_hs(), .vga_vs());

    task check_run;
        begin
            wait (led[0] === 1'b1);
            wait (led[0] === 1'b0);
            if (led[6:0] !== 7'b1011010) begin
                $display("CRC cmp=%h expected=%h rec=%h expected=%h words=%d expected=%d",
                         dut.cs_cmp, dut.ref_cs_cmp, dut.cs_rec, dut.ref_cs_rec,
                         dut.nwords, dut.ref_nwords);
                $fatal(1, "Tier 1 failure: switches=%b LEDs=%b", sw, led[6:0]);
            end
            $display("PASS image=%d quality=%d words=%d", sw[3], sw[1:0], dut.nwords);
        end
    endtask

    integer image_index, quality;
    initial begin
        repeat (20) @(negedge clk100);
        btn_c = 1'b1;
        repeat (12) @(negedge clk100);
        btn_c = 1'b0;
        check_run();

        // Change the switches without resetting or pressing Start again.
        for (image_index = 0; image_index < 2; image_index = image_index + 1)
            for (quality = 0; quality < 4; quality = quality + 1)
                if (image_index != 0 || quality != 0) begin
                    @(negedge clk100);
                    sw = {2'b00, image_index[0], 1'b0, quality[1:0]};
                    check_run();
                end

        $display("TB_CODEC_TOP: PASS (8 image/quality combinations)");
        $finish;
    end

    initial begin
        #50000000;
        $fatal(1, "Tier 1 regression timed out: LEDs=%b", led[6:0]);
    end
endmodule
