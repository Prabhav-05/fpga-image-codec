`timescale 1ns/1ps

module tb_codec_uart_pl;
    reg clk = 1'b0;
    always #5 clk = ~clk;

    reg rst = 1'b1;
    reg [31:0] command = 32'd0;
    wire [31:0] reply;
    wire busy, done, overflow, timeout;
    wire [2:0] quality;
    reg board_start = 1'b0;
    reg [1:0] board_q = 2'd2;          // SW[1:0]
    codec_uart_pl dut (
        .clk(clk), .rst(rst), .command(command), .reply(reply),
        .board_start(board_start), .board_q(board_q),
        .disp_addr(16'd0), .disp_orig(), .disp_recon(), .quality(quality),
        .busy(busy), .done(done), .overflow(overflow), .timeout(timeout)
    );

    reg [7:0] images [0:131071];
    reg [7:0] expected [0:65535];
    reg [31:0] expected_count [0:0];
    reg [31:0] response;

    task transact(input [1:0] operation, input [15:0] address, input [7:0] data);
        integer cycles;
        begin
            command = {!reply[31], operation, 5'd0, address, data};
            cycles = 0;
            while (reply[31] !== command[31] && cycles < 16) begin
                @(negedge clk);
                cycles = cycles + 1;
            end
            if (reply[31] !== command[31])
                $fatal(1, "Mailbox did not acknowledge operation %0d", operation);
            response = reply;
        end
    endtask

    // Wait for a board-initiated run to start and finish, then check the
    // word count and every reconstructed pixel through the mailbox.
    task check_board_run(input integer image, input integer q, input [511:0] what);
        reg [1023:0] path;
        integer addr, cycles;
        begin
            cycles = 0;
            while (!busy && cycles < 100) begin @(negedge clk); cycles = cycles + 1; end
            if (!busy) $fatal(1, "%0s: codec did not start", what);
            while (busy) @(negedge clk);
            if (quality !== q[2:0]) $fatal(1, "%0s: quality output %0d, expected %0d", what, quality, q);
            $sformat(path, "expected/image%0d/q%0d/n_words.mem", image, q);
            $readmemh(path, expected_count);
            transact(3, 0, 0);
            if (!done || overflow || timeout || response[24:8] !== expected_count[0][16:0])
                $fatal(1, "%0s: words %0d, expected %0d", what, response[24:8], expected_count[0]);
            if (response[7:0] !== q[7:0])
                $fatal(1, "%0s: READ_STATUS level %0d, expected %0d", what, response[7:0], q);
            $sformat(path, "expected/image%0d/q%0d/recon.mem", image, q);
            $readmemh(path, expected);
            for (addr = 0; addr < 65536; addr = addr + 1) begin
                transact(1, addr[15:0], 0);
                if (response[30] || response[7:0] !== expected[addr])
                    $fatal(1, "%0s: readback mismatch at %0d", what, addr);
            end
            $display("PASS %0s: image=%0d Q%0d words=%0d", what, image, q, expected_count[0]);
        end
    endtask

    // cmd_q: START_IMAGE data (0..3, or 255 = use the switches); quality: expected level
    task verify_image(input integer image, input integer cmd_q, input integer quality);
        reg [1023:0] path;
        integer addr;
        begin
            for (addr = 0; addr < 65536; addr = addr + 1) begin
                transact(0, addr[15:0], images[image*65536+addr]);
                if (response[30])
                    $fatal(1, "Image %0d upload failed at %0d", image, addr);
            end
            transact(2, 0, cmd_q[7:0]);
            if (response[30] || !response[29])
                $fatal(1, "Start did not acknowledge a running codec");
            transact(0, 16'hffff, 8'd0);
            if (!response[30])
                $fatal(1, "Accepted a pixel write while busy");
            transact(1, 0, 0);
            if (!response[30])
                $fatal(1, "Accepted a result read before completion");

            while (busy)
                @(negedge clk);
            $sformat(path, "expected/image%0d/q%0d/n_words.mem", image, quality);
            $readmemh(path, expected_count);
            if (!done || overflow || timeout || reply[24:8] !== expected_count[0][16:0])
                $fatal(1, "Image %0d Q%0d failed to complete with expected word count", image, quality);

            transact(3, 0, 0);
            if (response[7:0] !== quality[7:0])
                $fatal(1, "Image %0d: READ_STATUS level %0d, expected %0d", image, response[7:0], quality);
            $sformat(path, "expected/image%0d/q%0d/recon.mem", image, quality);
            $readmemh(path, expected);
            for (addr = 0; addr < 65536; addr = addr + 1) begin
                transact(1, addr[15:0], 0);
                if (response[30] || response[7:0] !== expected[addr])
                    $fatal(1, "Image %0d Q%0d readback mismatch at %0d: got %0h, expected %0h (reply %08h)",
                           image, quality, addr, response[7:0], expected[addr], response);
            end
            $display("PASS mailbox image=%0d START=%0d ran Q%0d words=%0d", image, cmd_q, quality, expected_count[0]);
        end
    endtask

    initial begin
        $readmemh("images.mem", images);
        repeat (5) @(negedge clk);
        rst = 1'b0;
        @(negedge clk);
        if (quality !== 3'd2 || busy) $fatal(1, "After reset: quality %0d (expected SW=2), busy %b", quality, busy);
        $display("PASS reset loads SW[1:0] into the quality (Q2) and stays idle");
        verify_image(0, 1, 1);                    // host START Q1 overrides SW=2
        verify_image(1, 3, 3);

        board_q = 2'd0;                           // move SW[1:0]: auto-restart at Q0
        check_board_run(1, 0, "SW[1:0] change restarts");
        board_start = 1'b1; @(negedge clk); board_start = 1'b0;   // BTNC
        check_board_run(1, 0, "BTNC re-run");

        rst = 1'b1; repeat (3) @(negedge clk); board_q = 2'd2; @(negedge clk); rst = 1'b0;   // BTND
        @(negedge clk);
        if (busy || done || quality !== 3'd2) $fatal(1, "After BTND: busy %b done %b quality %0d", busy, done, quality);
        board_start = 1'b1; @(negedge clk); board_start = 1'b0;
        check_board_run(1, 2, "BTND then BTNC keeps uploaded image");

        board_q = 2'd3; @(negedge clk);           // switch change before the host's next START
        repeat (5) @(negedge clk);
        while (busy) @(negedge clk);
        verify_image(0, 1, 1);                    // host START wins over SW=3
        board_q = 2'd0; repeat (3) @(negedge clk);  // SW=0: codec auto-restarts at Q0
        while (busy) @(negedge clk);
        verify_image(0, 255, 0);                  // START "use switches": runs at Q0
        board_q = 2'd2; repeat (3) @(negedge clk);
        while (busy) @(negedge clk);
        verify_image(1, 255, 2);                  // new upload, switches at Q2
        $display("TB_CODEC_UART_PL: PASS (uploads, readbacks and board controls)");
        $finish;
    end

    initial begin
        #60000000;
        $fatal(1, "UART mailbox simulation timed out");
    end
endmodule
