module idct2d_stream (
    input wire clk,
    input wire rst,

    // Input: row-major dequantized coefficients, 64 per block.
    input wire valid_in,
    output wire ready_in,
    input wire signed [19:0] data_in,
    input wire last_in,

    // Output: row-major reconstructed pixels, 64 per block.
    output wire valid_out,
    input wire ready_out,
    output wire [7:0] data_out,
    output wire last_out,

    output wire busy,
    output reg done,
    output reg overflow
);

    // -----------------------------------------
    // Two input coefficient block buffers
    // -----------------------------------------

    reg signed [19:0] input_mem0 [0:63];
    reg signed [19:0] input_mem1 [0:63];

    reg capture_bank;
    reg [5:0] input_count;
    reg in_full0, in_full1;

    assign ready_in = capture_bank ? !in_full1 : !in_full0;

    // -----------------------------------------
    // IDCT core interface
    // -----------------------------------------

    localparam C_IDLE  = 2'd0;
    localparam C_START = 2'd1;
    localparam C_WAIT  = 2'd2;

    reg [1:0] compute_state;
    reg compute_bank;
    reg compute_out_bank;
    reg next_bank;          // FIX (R4): take input banks strictly in arrival order
    wire core_start;
    wire core_busy;
    wire core_done;

    wire signed [19:0] core_coeff [7:0][7:0];
    wire [7:0] core_pixel [7:0][7:0];

    assign core_start = (compute_state == C_START);

    genvar r, c;
    generate
        for (r = 0; r < 8; r = r + 1) begin : CORE_ROWS
            for (c = 0; c < 8; c = c + 1) begin : CORE_COLS
                assign core_coeff[r][c] = compute_bank ?
                    input_mem1[r*8+c] : input_mem0[r*8+c];
            end
        end
    endgenerate

    idct2d_core idct_core (
        .clk(clk),
        .rst(rst),
        .start(core_start),
        .block_coeff(core_coeff),
        .block_pixel(core_pixel),
        .busy(core_busy),
        .done(core_done)
    );

    // -----------------------------------------
    // Core controller
    // -----------------------------------------

    // -----------------------------------------
    // Two output pixel buffers
    // -----------------------------------------

    reg [7:0] output_mem0 [0:63];
    reg [7:0] output_mem1 [0:63];

    reg out_full0, out_full1;
    reg out_write_bank;
    reg out_read_bank;
    reg out_active;
    reg [5:0] output_index;

    wire selected_output_free;
    assign selected_output_free = out_write_bank ?
        (!out_full1 && !(out_active && out_read_bank)) :
        (!out_full0 && !(out_active && !out_read_bank));

    // -----------------------------------------
    // Output stream
    // -----------------------------------------

    assign valid_out = out_active;
    assign last_out = out_active && (output_index == 6'd63);
    assign data_out = out_read_bank ?
        output_mem1[output_index] : output_mem0[output_index];

    assign busy = (input_count != 6'd0) || in_full0 || in_full1 ||
                  (compute_state != C_IDLE) || core_busy ||
                  out_full0 || out_full1 || out_active;

    // -----------------------------------------
    // Main sequential logic
    // -----------------------------------------

    integer i;
    always @(posedge clk) begin
        if (rst) begin
            capture_bank <= 1'b0;
            input_count <= 6'd0;
            in_full0 <= 1'b0;
            in_full1 <= 1'b0;

            compute_bank <= 1'b0;
            compute_out_bank <= 1'b0;
            compute_state <= C_IDLE;
            next_bank <= 1'b0;

            out_full0 <= 1'b0;
            out_full1 <= 1'b0;
            out_write_bank <= 1'b0;
            out_read_bank <= 1'b0;
            out_active <= 1'b0;
            output_index <= 6'd0;

            done <= 1'b0;
            overflow <= 1'b0;
        end
        else begin
            done <= 1'b0;

            // ---------------------------------
            // 1. Collect an input coefficient block
            // ---------------------------------

            if (valid_in && ready_in) begin
                if (!capture_bank)
                    input_mem0[input_count] <= data_in;
                else
                    input_mem1[input_count] <= data_in;

                if (last_in != (input_count == 6'd63))
                    overflow <= 1'b1;

                if (input_count == 6'd63) begin
                    if (last_in) begin
                        if (!capture_bank)
                            in_full0 <= 1'b1;
                        else
                            in_full1 <= 1'b1;
                        capture_bank <= ~capture_bank;
                    end
                    input_count <= 6'd0;
                end
                else if (last_in) begin
                    // Early block marker: discard the partial block.
                    input_count <= 6'd0;
                end
                else begin
                    input_count <= input_count + 6'd1;
                end
            end

            // ---------------------------------
            // 2. Schedule IDCT block processing
            // ---------------------------------

            case (compute_state)
                C_IDLE: begin
                    if (selected_output_free) begin
                        if (!next_bank && in_full0) begin
                            compute_bank <= 1'b0;
                            compute_out_bank <= out_write_bank;
                            compute_state <= C_START;
                            next_bank <= 1'b1;
                        end
                        else if (next_bank && in_full1) begin
                            compute_bank <= 1'b1;
                            compute_out_bank <= out_write_bank;
                            compute_state <= C_START;
                            next_bank <= 1'b0;
                        end
                    end
                end

                C_START: begin
                    // The core samples the selected input matrix on this edge.
                    if (!compute_bank)
                        in_full0 <= 1'b0;
                    else
                        in_full1 <= 1'b0;
                    compute_state <= C_WAIT;
                end

                C_WAIT: begin
                    if (core_done) begin
                        if (!compute_out_bank) begin
                            for (i = 0; i < 64; i = i + 1)
                                output_mem0[i] <= core_pixel[i/8][i%8];
                            out_full0 <= 1'b1;
                        end
                        else begin
                            for (i = 0; i < 64; i = i + 1)
                                output_mem1[i] <= core_pixel[i/8][i%8];
                            out_full1 <= 1'b1;
                        end
                        out_write_bank <= ~compute_out_bank;
                        compute_state <= C_IDLE;
                    end
                end

                default: compute_state <= C_IDLE;
            endcase

            // ---------------------------------
            // 3. Backpressure-aware pixel serializer
            // ---------------------------------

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
