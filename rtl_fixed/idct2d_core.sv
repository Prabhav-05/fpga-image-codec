module idct2d_core (
    input wire clk,
    input wire rst,
    input wire start,
    input wire signed [19:0] block_coeff [7:0][7:0],
    output wire [7:0] block_pixel [7:0][7:0],
    output wire busy,
    output reg done
);

    localparam S_IDLE  = 3'd0;
    localparam S_ROW_SEND = 3'd1;
    localparam S_ROW_WAIT = 3'd2;
    localparam S_COL_SEND = 3'd3;
    localparam S_COL_WAIT = 3'd4;

    reg [2:0] state;
    reg [2:0] vector_index;

    reg signed [19:0] coeff_mem [0:7][0:7];
    reg signed [39:0] intermediate [0:7][0:7];
    reg [7:0] pixel_mem [0:7][0:7];

    wire signed [39:0] idct_input [7:0];
    wire signed [55:0] idct_output [7:0];
    wire idct_ready_in;
    wire idct_valid_out;

    wire idct_valid_in;
    assign idct_valid_in = (state == S_ROW_SEND) ||
                           (state == S_COL_SEND);

    assign busy = (state != S_IDLE);

    // First pass: transform each coefficient column (u direction).
    // Second pass: transform each intermediate spatial row (v direction).
    genvar g;
    generate
        for (g = 0; g < 8; g = g + 1) begin : IDCT_VECTOR_INPUT
            assign idct_input[g] =
                (state == S_ROW_SEND) ?
                    {{20{coeff_mem[g][vector_index][19]}},
                      coeff_mem[g][vector_index]} :
                (state == S_COL_SEND) ?
                    intermediate[vector_index][g] : 40'sd0;
        end
    endgenerate

    idct #(.IN_W(40), .OUT_W(56)) idct_vector (
        .clk(clk),
        .rst(rst),
        .valid_in(idct_valid_in),
        .ready_in(idct_ready_in),
        .X(idct_input),
        .valid_out(idct_valid_out),
        .ready_out(1'b1),
        .x(idct_output)
    );

    // Convert a Q30 IDCT result to a level-shifted 8-bit pixel.
    function [7:0] clip_pixel;
        input signed [55:0] value;
        reg signed [56:0] rounded;
        reg signed [56:0] integer_value;
        begin
            rounded = {value[55], value} + 57'sd536870912;
            integer_value = (rounded >>> 30) + 57'sd128;
            if (integer_value < 0)
                clip_pixel = 8'd0;
            else if (integer_value > 255)
                clip_pixel = 8'd255;
            else
                clip_pixel = integer_value[7:0];
        end
    endfunction

    // Expose the completed reconstructed block.
    genvar r, c;
    generate
        for (r = 0; r < 8; r = r + 1) begin : PIXEL_ROWS
            for (c = 0; c < 8; c = c + 1) begin : PIXEL_COLS
                assign block_pixel[r][c] = pixel_mem[r][c];
            end
        end
    endgenerate

    integer i, j;
    always @(posedge clk) begin
        if (rst) begin
            state <= S_IDLE;
            vector_index <= 3'd0;
            done <= 1'b0;
            for (i = 0; i < 8; i = i + 1) begin
                for (j = 0; j < 8; j = j + 1) begin
                    coeff_mem[i][j] <= 20'sd0;
                    intermediate[i][j] <= 40'sd0;
                    pixel_mem[i][j] <= 8'd128;
                end
            end
        end
        else begin
            done <= 1'b0;
            case (state)
                S_IDLE: begin
                    if (start) begin
                        for (i = 0; i < 8; i = i + 1)
                            for (j = 0; j < 8; j = j + 1)
                                coeff_mem[i][j] <= block_coeff[i][j];
                        vector_index <= 3'd0;
                        state <= S_ROW_SEND;
                    end
                end

                S_ROW_SEND: begin
                    if (idct_ready_in)
                        state <= S_ROW_WAIT;
                end

                S_ROW_WAIT: begin
                    if (idct_valid_out) begin
                        for (i = 0; i < 8; i = i + 1)
                            intermediate[i][vector_index] <= idct_output[i][39:0];

                        if (vector_index == 3'd7) begin
                            vector_index <= 3'd0;
                            state <= S_COL_SEND;
                        end
                        else begin
                            vector_index <= vector_index + 3'd1;
                            state <= S_ROW_SEND;
                        end
                    end
                end

                S_COL_SEND: begin
                    if (idct_ready_in)
                        state <= S_COL_WAIT;
                end

                S_COL_WAIT: begin
                    if (idct_valid_out) begin
                        for (i = 0; i < 8; i = i + 1)
                            pixel_mem[vector_index][i] <= clip_pixel(idct_output[i]);

                        if (vector_index == 3'd7) begin
                            state <= S_IDLE;
                            vector_index <= 3'd0;
                            done <= 1'b1;
                        end
                        else begin
                            vector_index <= vector_index + 3'd1;
                            state <= S_COL_SEND;
                        end
                    end
                end

                default: state <= S_IDLE;
            endcase
        end
    end

endmodule
