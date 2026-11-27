module dct2d_stream (
    input wire clk,
    input wire rst,

    // Input pixel stream
    input wire valid_in,
    output wire ready_in,
    input wire [7:0] pixel_in,
    input wire last_in,
    input wire [1:0] Q_level_in,

    // Output coefficient stream
    output wire valid_out,
    input wire ready_out,
    output wire signed [11:0] data_out,
    output wire last_out,
    output wire [1:0] Q_level_out,

    output wire busy,
    output reg done,
    output reg overflow
);

    // -----------------------------------------
    // Input ping-pong buffers
    // -----------------------------------------

    reg signed [7:0] input_mem0 [0:63];
    reg signed [7:0] input_mem1 [0:63];

    reg capture_bank;
    reg [5:0] pixel_count;
    reg in_full0, in_full1;
    reg [1:0] input_q_level0, input_q_level1;

    assign ready_in = capture_bank ? !in_full1 : !in_full0;

    // -----------------------------------------
    // DCT core interface
    // -----------------------------------------

    localparam C_IDLE  = 2'd0,
               C_START = 2'd1,
               C_WAIT  = 2'd2,
               C_STORE = 2'd3;

    reg [1:0] compute_state;
    reg compute_bank;
    reg [1:0] compute_q_level;
    wire signed [7:0] core_pixels [0:7][0:7];
    wire signed [11:0] core_coeff [0:7][0:7];

    genvar r, c;
    generate
        for (r = 0; r < 8; r = r + 1) begin : CORE_ROWS
            for (c = 0; c < 8; c = c + 1) begin : CORE_COLS
                assign core_pixels[r][c] = compute_bank ?
                    input_mem1[r*8+c] : input_mem0[r*8+c];
            end
        end
    endgenerate

    wire core_done;
    dct2d_core dct_core (
        .clk(clk),
        .rst(rst),
        .start(compute_state == C_START),
        .block_pixel(core_pixels),
        .block_dct(core_coeff),
        .done(core_done)
    );

    // -----------------------------------------
    // Output ping-pong buffers
    // -----------------------------------------

    reg signed [11:0] output_mem0 [0:63];
    reg signed [11:0] output_mem1 [0:63];

    reg out_full0, out_full1;
    reg [1:0] output_q_level0, output_q_level1;
    reg out_write_bank;
    reg out_read_bank;
    reg out_active;
    reg [5:0] output_index;

    integer i;

    // The serializer presents the current coefficient continuously.
    // It advances only when valid_out && ready_out are both high.
    assign valid_out = out_active;
    assign last_out = out_active && (output_index == 6'd63);

    assign data_out = out_read_bank ?
        output_mem1[output_index] : output_mem0[output_index];
    assign Q_level_out = out_read_bank ?
        output_q_level1 : output_q_level0;

    assign busy = (pixel_count != 0) ||
                  in_full0 || in_full1 ||
                  (compute_state != C_IDLE) ||
                  out_active || out_full0 || out_full1;

    // -----------------------------------------
    // Main sequential logic
    // -----------------------------------------

    always @(posedge clk) begin
        if (rst) begin
            // Input control
            capture_bank <= 1'b0;
            pixel_count <= 6'd0;
            in_full0 <= 1'b0;
            in_full1 <= 1'b0;
            input_q_level0 <= 2'b00;
            input_q_level1 <= 2'b00;

            // DCT control
            compute_bank <= 1'b0;
            compute_q_level <= 2'b00;
            compute_state <= C_IDLE;

            // Output control
            out_full0 <= 1'b0;
            out_full1 <= 1'b0;
            output_q_level0 <= 2'b00;
            output_q_level1 <= 2'b00;
            out_write_bank <= 1'b0;
            out_read_bank <= 1'b0;
            out_active <= 1'b0;
            output_index <= 6'd0;

            // Status
            done <= 1'b0;
            overflow <= 1'b0;
        end
        else begin
            done <= 1'b0;

            // -------------------------------------
            // 1. Input block collection
            // -------------------------------------

            if (valid_in && ready_in) begin
                if (pixel_count == 6'd0) begin
                    if (!capture_bank)
                        input_q_level0 <= Q_level_in;
                    else
                        input_q_level1 <= Q_level_in;
                end

                if (!capture_bank) begin
                    input_mem0[pixel_count] <=
                        $signed({1'b0, pixel_in}) - 9'sd128;
                end
                else begin
                    input_mem1[pixel_count] <=
                        $signed({1'b0, pixel_in}) - 9'sd128;
                end

                if (last_in != (pixel_count == 6'd63))
                    overflow <= 1'b1;

                if (pixel_count == 6'd63) begin
                    if (last_in) begin
                        if (!capture_bank)
                            in_full0 <= 1'b1;
                        else
                            in_full1 <= 1'b1;

                        capture_bank <= ~capture_bank;
                    end
                    pixel_count <= 6'd0;
                end
                else if (last_in) begin
                    // Early last marker: discard this partial block.
                    pixel_count <= 6'd0;
                end
                else begin
                    pixel_count <= pixel_count + 6'd1;
                end
            end

            // -------------------------------------
            // 2. DCT computation control
            // -------------------------------------

            case (compute_state)
                C_IDLE: begin
                    if (compute_bank ? in_full1 : in_full0) begin
                        compute_q_level <= compute_bank ? input_q_level1 : input_q_level0;
                        compute_state <= C_START;
                    end
                end

                C_START: compute_state <= C_WAIT;
                C_WAIT:  if (core_done) compute_state <= C_STORE;

                C_STORE: begin
                    if (!out_write_bank) begin
                        if (!out_full0 && !(out_active && !out_read_bank)) begin
                            for (i = 0; i < 64; i = i + 1)
                                output_mem0[i] <= core_coeff[i/8][i%8];

                            out_full0 <= 1'b1;
                            output_q_level0 <= compute_q_level;
                            if (!compute_bank) in_full0 <= 1'b0;
                            else               in_full1 <= 1'b0;
                            compute_bank <= ~compute_bank;
                            out_write_bank <= 1'b1;
                            compute_state <= C_IDLE;
                        end
                    end
                    else begin
                        if (!out_full1 && !(out_active && out_read_bank)) begin
                            for (i = 0; i < 64; i = i + 1)
                                output_mem1[i] <= core_coeff[i/8][i%8];

                            out_full1 <= 1'b1;
                            output_q_level1 <= compute_q_level;
                            if (!compute_bank) in_full0 <= 1'b0;
                            else               in_full1 <= 1'b0;
                            compute_bank <= ~compute_bank;
                            out_write_bank <= 1'b0;
                            compute_state <= C_IDLE;
                        end
                    end
                end

                default: compute_state <= C_IDLE;
            endcase

            // -------------------------------------
            // 3. Backpressure-aware output serializer
            // -------------------------------------

            if (!out_active) begin
                if (out_full0) begin
                    out_full0 <= 1'b0;
                    out_read_bank <= 1'b0;
                    output_index <= 6'd0;
                    out_active <= 1'b1;
                end
                else if (out_full1) begin
                    out_full1 <= 1'b0;
                    out_read_bank <= 1'b1;
                    output_index <= 6'd0;
                    out_active <= 1'b1;
                end
            end
            else if (ready_out) begin
                if (output_index == 6'd63) begin
                    done <= 1'b1;
                    output_index <= 6'd0;

                    // Switch directly to the other completed block,
                    // if it is already waiting.
                    if (!out_read_bank && out_full1) begin
                        out_full1 <= 1'b0;
                        out_read_bank <= 1'b1;
                        out_active <= 1'b1;
                    end
                    else if (out_read_bank && out_full0) begin
                        out_full0 <= 1'b0;
                        out_read_bank <= 1'b0;
                        out_active <= 1'b1;
                    end
                    else begin
                        out_active <= 1'b0;
                    end
                end
                else begin
                    output_index <= output_index + 6'd1;
                end
            end
        end
    end

endmodule
