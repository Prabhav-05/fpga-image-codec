module rle_decoder_stream (
    input wire clk,
    input wire rst,

    // Encoded token input
    input wire valid_in,
    output wire ready_in,
    input wire [18:0] token_in,
    input wire [1:0] Q_level_in,

    // Decoded zigzag-order coefficient output
    output reg valid_out,
    input wire ready_out,
    output reg signed [11:0] data_out,
    output reg last_out,
    output reg [1:0] Q_level_out,

    output wire busy,
    output reg error
);

    localparam TYPE_AC  = 2'b00;
    localparam TYPE_ZRL = 2'b01;
    localparam TYPE_EOB = 2'b10;
    localparam TYPE_DC  = 2'b11;

    localparam ST_TOKEN      = 3'd0;
    localparam ST_AC_ZEROS   = 3'd1;
    localparam ST_AC_LEVEL   = 3'd2;
    localparam ST_ZRL        = 3'd3;
    localparam ST_EOB_FILL   = 3'd4;
    localparam ST_EXPECT_EOB = 3'd5;

    reg [2:0] state;
    reg [6:0] coeff_index;       // 0..64
    reg [3:0] pending_zeros;
    reg signed [11:0] pending_level;
    reg signed [11:0] prev_dc;

    wire output_slot_available;
    assign output_slot_available = !valid_out || ready_out;

    assign ready_in = ((state == ST_TOKEN) ||
                       (state == ST_EXPECT_EOB)) &&
                       output_slot_available;
    assign busy = !ready_in;

    wire signed [12:0] dc_sum;
    assign dc_sum = {prev_dc[11], prev_dc} + $signed(token_in[12:0]);

    always @(posedge clk) begin
        if (rst) begin
            state <= ST_TOKEN;
            coeff_index <= 7'd0;
            pending_zeros <= 4'd0;
            pending_level <= 12'sd0;
            prev_dc <= 12'sd0;
            valid_out <= 1'b0;
            data_out <= 12'sd0;
            last_out <= 1'b0;
            Q_level_out <= 2'b00;
            error <= 1'b0;
        end
        else begin
            if (valid_out && ready_out)
                valid_out <= 1'b0;

            case (state)
                // ---------------------------------
                // Read the next encoded token
                // ---------------------------------
                ST_TOKEN: begin
                    if (valid_in && ready_in) begin
                        case (token_in[18:17])
                            TYPE_DC: begin
                                if (coeff_index != 7'd0) begin
                                    error <= 1'b1;
                                end
                                else begin
                                    if (dc_sum[12] != dc_sum[11])
                                        error <= 1'b1;
                                    prev_dc <= dc_sum[11:0];
                                    Q_level_out <= Q_level_in;
                                    data_out <= dc_sum[11:0];
                                    valid_out <= 1'b1;
                                    last_out <= 1'b0;
                                    coeff_index <= 7'd1;
                                end
                            end

                            TYPE_AC: begin
                                if (coeff_index == 7'd0 || coeff_index >= 7'd64 ||
                                    (coeff_index + {3'b000, token_in[16:13]}) > 7'd63 ||
                                    token_in[12] != token_in[11]) begin
                                    error <= 1'b1;
                                end
                                else begin
                                    pending_level <= token_in[11:0];
                                    if (token_in[16:13] == 4'd0) begin
                                        data_out <= token_in[11:0];
                                        valid_out <= 1'b1;
                                        last_out <= (coeff_index == 7'd63);
                                        if (coeff_index == 7'd63) begin
                                            coeff_index <= 7'd64;
                                            state <= ST_EXPECT_EOB;
                                        end
                                        else begin
                                            coeff_index <= coeff_index + 7'd1;
                                        end
                                    end
                                    else begin
                                        data_out <= 12'sd0;
                                        valid_out <= 1'b1;
                                        last_out <= 1'b0;
                                        coeff_index <= coeff_index + 7'd1;
                                        pending_zeros <= token_in[16:13] - 4'd1;
                                        if (token_in[16:13] == 4'd1)
                                            state <= ST_AC_LEVEL;
                                        else
                                            state <= ST_AC_ZEROS;
                                    end
                                end
                            end

                            TYPE_ZRL: begin
                                // A ZRL must leave room for a following
                                // nonzero AC coefficient.
                                if (coeff_index == 7'd0 || coeff_index > 7'd47) begin
                                    error <= 1'b1;
                                end
                                else begin
                                    data_out <= 12'sd0;
                                    valid_out <= 1'b1;
                                    last_out <= 1'b0;
                                    coeff_index <= coeff_index + 7'd1;
                                    pending_zeros <= 4'd15;
                                    state <= ST_ZRL;
                                end
                            end

                            TYPE_EOB: begin
                                if (coeff_index == 7'd0) begin
                                    error <= 1'b1;
                                end
                                else if (coeff_index == 7'd64) begin
                                    // Last coefficient was already emitted.
                                    coeff_index <= 7'd0;
                                    state <= ST_TOKEN;
                                end
                                else begin
                                    // EOB fills all remaining positions with zero.
                                    data_out <= 12'sd0;
                                    valid_out <= 1'b1;
                                    last_out <= (coeff_index == 7'd63);
                                    if (coeff_index == 7'd63) begin
                                        coeff_index <= 7'd0;
                                        state <= ST_TOKEN;
                                    end
                                    else begin
                                        coeff_index <= coeff_index + 7'd1;
                                        state <= ST_EOB_FILL;
                                    end
                                end
                            end

                            default: error <= 1'b1;
                        endcase
                    end
                end

                // ---------------------------------
                // Emit remaining zeros for RUN/LEVEL
                // ---------------------------------
                ST_AC_ZEROS: begin
                    if (output_slot_available) begin
                        data_out <= 12'sd0;
                        valid_out <= 1'b1;
                        last_out <= 1'b0;
                        coeff_index <= coeff_index + 7'd1;
                        if (pending_zeros == 4'd1) begin
                            pending_zeros <= 4'd0;
                            state <= ST_AC_LEVEL;
                        end
                        else begin
                            pending_zeros <= pending_zeros - 4'd1;
                        end
                    end
                end

                // ---------------------------------
                // Emit the AC nonzero level
                // ---------------------------------
                ST_AC_LEVEL: begin
                    if (output_slot_available) begin
                        data_out <= pending_level;
                        valid_out <= 1'b1;
                        last_out <= (coeff_index == 7'd63);
                        if (coeff_index == 7'd63) begin
                            coeff_index <= 7'd64;
                            state <= ST_EXPECT_EOB;
                        end
                        else begin
                            coeff_index <= coeff_index + 7'd1;
                            state <= ST_TOKEN;
                        end
                    end
                end

                // ---------------------------------
                // Emit the remaining 15 ZRL zeros
                // (the first zero was emitted on token acceptance)
                // ---------------------------------
                ST_ZRL: begin
                    if (output_slot_available) begin
                        data_out <= 12'sd0;
                        valid_out <= 1'b1;
                        last_out <= 1'b0;
                        coeff_index <= coeff_index + 7'd1;
                        if (pending_zeros == 4'd1) begin
                            pending_zeros <= 4'd0;
                            state <= ST_TOKEN;
                        end
                        else begin
                            pending_zeros <= pending_zeros - 4'd1;
                        end
                    end
                end

                // ---------------------------------
                // Fill trailing zeros after EOB
                // ---------------------------------
                ST_EOB_FILL: begin
                    if (output_slot_available) begin
                        data_out <= 12'sd0;
                        valid_out <= 1'b1;
                        last_out <= (coeff_index == 7'd63);
                        if (coeff_index == 7'd63) begin
                            coeff_index <= 7'd0;
                            state <= ST_TOKEN;
                        end
                        else begin
                            coeff_index <= coeff_index + 7'd1;
                        end
                    end
                end

                // ---------------------------------
                // A block whose 64th coefficient was
                // represented by a DC/AC token still
                // requires the encoder's EOB token.
                // ---------------------------------
                ST_EXPECT_EOB: begin
                    if (valid_in && ready_in) begin
                        if (token_in[18:17] == TYPE_EOB) begin
                            coeff_index <= 7'd0;
                            state <= ST_TOKEN;
                        end
                        else begin
                            error <= 1'b1;
                        end
                    end
                end

                default: begin
                    state <= ST_TOKEN;
                    error <= 1'b1;
                end
            endcase
        end
    end
endmodule
