// AXI GPIO mailbox. The PS holds command stable until reply[31] echoes
// command[31]. The GPIO and codec share the same clock.
//
// Board controls (debounced in codec_uart_top):
//   board_start : 1-cycle pulse from BTNC. Re-runs the codec on the image
//                 currently held in image BRAM, at the selected quality.
//   board_q     : SW[1:0]. Loaded at reset, and again whenever the switches
//                 change. After the first run the codec restarts by itself
//                 when the quality changes (codec_ctrl AUTO_RESTART).
// START_IMAGE data 0..3 sets the quality explicitly; data 8'hFF starts at
// the current selection (the switches, unless a later host START changed
// it). READ_STATUS returns the level of the last run in reply[7:0].
module codec_uart_pl (
    input wire clk,
    input wire rst,
    input wire [31:0] command,
    output wire [31:0] reply,
    input wire board_start,
    input wire [1:0] board_q,
    input wire [15:0] disp_addr,
    output wire [7:0] disp_orig,
    output wire [7:0] disp_recon,
    output wire [2:0] quality,
    output wire busy,
    output wire done,
    output wire overflow,
    output wire timeout
);
    localparam WRITE_PIXEL = 2'd0,
               READ_PIXEL  = 2'd1,
               START_IMAGE = 2'd2,
               READ_STATUS = 2'd3;

    reg ack, error;
    reg wait_start, wait_pixel;
    reg start_req;
    reg [2:0] q_cfg;
    wire [2:0] q_run;                 // level latched by the last run
    reg [1:0] board_q_d;
    reg [7:0] read_pixel;
    wire [1:0] operation = command[30:29];
    wire [15:0] host_addr = command[23:8];
    wire request = (command[31] != ack) && !wait_start && !wait_pixel;
    wire upload = request && operation == WRITE_PIXEL && !busy;
    wire [7:0] host_rec_data;
    wire [16:0] nwords;

    assign reply = {ack, error, busy, done, overflow, timeout, 1'b0, nwords, read_pixel};
    // Selected level. Equals the level of the last run except before the first
    // run after reset, when it shows what BTNC would use.
    assign quality = q_cfg;

    codec_core #(.AUTO_RESTART(1), .REF_EN(0), .HOST_IMAGE(1)) u_core (
        .clk(clk), .rst(rst), .start_req(start_req | (board_start & !rst)),
        .q_cfg(q_cfg), .img_cfg(1'b1),
        .disp_addr(disp_addr), .disp_orig(disp_orig), .disp_recon(disp_recon),
        .q_sel(q_run), .busy(busy), .done(done), .overflow(overflow), .timeout(timeout),
        .nwords(nwords), .host_img_we(upload), .host_addr(host_addr),
        .host_img_data(command[7:0]), .host_rec_data(host_rec_data)
    );

    always @(posedge clk) begin
        start_req <= 1'b0;
        board_q_d <= board_q;
        if (rst) begin
            ack <= 1'b0;
            error <= 1'b0;
            wait_start <= 1'b0;
            wait_pixel <= 1'b0;
            q_cfg <= {1'b0, board_q};
            read_pixel <= 8'd0;
        end else begin
            if (board_q != board_q_d)
                q_cfg <= {1'b0, board_q};
            if (wait_start) begin
                if (busy) begin
                    wait_start <= 1'b0;
                    ack <= command[31];
                end
            end else if (wait_pixel) begin
                read_pixel <= host_rec_data;
                wait_pixel <= 1'b0;
                ack <= command[31];
            end else if (request) begin
                error <= 1'b0;
                case (operation)
                    WRITE_PIXEL: begin
                        error <= busy;
                        ack <= command[31];
                    end
                    READ_PIXEL: begin
                        if (done && !busy)
                            wait_pixel <= 1'b1;
                        else begin
                            error <= 1'b1;
                            ack <= command[31];
                        end
                    end
                    START_IMAGE: begin
                        if (!busy && (command[7:0] < 8'd4 || command[7:0] == 8'hFF)) begin
                            if (command[7:0] != 8'hFF)
                                q_cfg <= {1'b0, command[1:0]};
                            start_req <= 1'b1;
                            wait_start <= 1'b1;
                        end else begin
                            error <= 1'b1;
                            ack <= command[31];
                        end
                    end
                    READ_STATUS: begin
                        read_pixel <= {6'd0, q_run[1:0]};
                        ack <= command[31];
                    end
                endcase
            end
        end
    end
endmodule
