
module rle_encoder_stream (
    input wire clk,
    input wire rst,

    // Input: Zigzag
    input wire valid_in,
    output wire ready_in,
    input wire signed [11:0] data_in,
    input wire last_in,

    // Output: Encoded stream
    output reg valid_out,
    input wire ready_out,
    output reg [18:0] data_out,

    output wire busy,
    output reg error
);

    // -----------------------------------------
    // Symbol types
    // -----------------------------------------

    localparam TYPE_AC  = 2'b00;
    localparam TYPE_ZRL = 2'b01;
    localparam TYPE_EOB = 2'b10;
    localparam TYPE_DC  = 2'b11;

    // -----------------------------------------
    // FSM states
    // -----------------------------------------

    localparam ST_INPUT    = 2'b00;
    localparam ST_AC       = 2'b01;
    localparam ST_EOB      = 2'b10;
    localparam ST_EOB_WAIT = 2'b11;

    reg [1:0] state;

    // -----------------------------------------
    // Block and run tracking
    // -----------------------------------------

    reg [5:0] coeff_count;
    reg [6:0] zero_run;

    // Previous block's DC coefficient
    reg signed [11:0] prev_dc;

    // Pending AC coefficient
    reg signed [11:0] pending_level;
    reg [6:0] pending_run;
    reg pending_last;

    // -----------------------------------------
    // DC difference
    // -----------------------------------------

    wire signed [12:0] dc_difference;

    assign dc_difference =
        {data_in[11], data_in} -
        {prev_dc[11], prev_dc};

    // -----------------------------------------
    // Handshaking
    // -----------------------------------------

    wire output_slot_available;
    wire end_of_block;

    assign output_slot_available = !valid_out || ready_out;

    assign ready_in =
        (state == ST_INPUT) && output_slot_available;

    assign busy = !ready_in;

    assign end_of_block =
        last_in || (coeff_count == 6'd63);

    // -----------------------------------------
    // Sequential logic
    // -----------------------------------------

    always @(posedge clk) begin
        if (rst) begin
            state <= ST_INPUT;

            valid_out <= 1'b0;
            data_out <= 19'd0;

            coeff_count <= 6'd0;
            zero_run <= 7'd0;

            prev_dc <= 12'sd0;

            pending_level <= 12'sd0;
            pending_run <= 7'd0;
            pending_last <= 1'b0;

            error <= 1'b0;
        end
        else begin

            // Clear output valid when the receiver
            // accepts the current symbol.
            if (valid_out && ready_out)
                valid_out <= 1'b0;

            case (state)

                // ---------------------------------
                // Accept input coefficients
                // ---------------------------------

                ST_INPUT: begin

                    if (valid_in && ready_in) begin

                        // Check the block-ending marker.
                        if (last_in != (coeff_count == 6'd63))
                            error <= 1'b1;

                        // Advance coefficient position.
                        if (coeff_count == 6'd63)
                            coeff_count <= 6'd0;
                        else
                            coeff_count <= coeff_count + 6'd1;

                        // ---------------------------------
                        // First coefficient: DC differential
                        // ---------------------------------

                        if (coeff_count == 6'd0) begin

                            data_out <= {
                                TYPE_DC,
                                4'b0000,
                                dc_difference
                            };

                            valid_out <= 1'b1;

                            // Preserve DC predictor across blocks.
                            prev_dc <= data_in;

                            zero_run <= 7'd0;

                            if (end_of_block)
                                state <= ST_EOB;

                        end

                        // ---------------------------------
                        // Zero AC coefficient
                        // ---------------------------------

                        else if (data_in == 12'sd0) begin

                            if (end_of_block) begin
                                // Trailing zeros are represented by EOB.
                                state <= ST_EOB;
                            end
                            else begin
                                zero_run <= zero_run + 7'd1;
                            end

                        end

                        // ---------------------------------
                        // Nonzero AC coefficient
                        // ---------------------------------

                        else begin

                            zero_run <= 7'd0;

                            if (zero_run >= 7'd16) begin

                                // Save the coefficient while ZRL
                                // symbols are emitted.
                                pending_level <= data_in;
                                pending_run <= zero_run - 7'd16;
                                pending_last <= end_of_block;

                                // Emit first ZRL.
                                data_out <= {
                                    TYPE_ZRL,
                                    17'b0
                                };

                                valid_out <= 1'b1;
                                state <= ST_AC;

                            end
                            else begin

                                // Run fits in four bits.
                                data_out <= {
                                    TYPE_AC,
                                    zero_run[3:0],
                                    data_in[11],
                                    data_in
                                };

                                valid_out <= 1'b1;

                                if (end_of_block)
                                    state <= ST_EOB;

                            end
                        end
                    end
                end

                // ---------------------------------
                // Emit remaining ZRLs and AC symbol
                // ---------------------------------

                ST_AC: begin

                    if (output_slot_available) begin

                        if (pending_run >= 7'd16) begin

                            data_out <= {
                                TYPE_ZRL,
                                17'b0
                            };

                            valid_out <= 1'b1;

                            pending_run <= pending_run - 7'd16;

                        end
                        else begin

                            // Emit remaining RUN/LEVEL symbol.
                            data_out <= {
                                TYPE_AC,
                                pending_run[3:0],
                                pending_level[11],
                                pending_level
                            };

                            valid_out <= 1'b1;

                            if (pending_last)
                                state <= ST_EOB;
                            else
                                state <= ST_INPUT;

                        end
                    end
                end

                // ---------------------------------
                // Emit EOB
                // ---------------------------------

                ST_EOB: begin

                    if (output_slot_available) begin

                        data_out <= {
                            TYPE_EOB,
                            17'b0
                        };

                        valid_out <= 1'b1;
                        state <= ST_EOB_WAIT;

                    end
                end

                // ---------------------------------
                // Wait for EOB to be accepted
                // ---------------------------------

                ST_EOB_WAIT: begin

                    if (valid_out && ready_out) begin

                        state <= ST_INPUT;

                        coeff_count <= 6'd0;
                        zero_run <= 7'd0;

                        pending_run <= 7'd0;
                        pending_last <= 1'b0;

                        // prev_dc deliberately retained.

                    end
                end

                default: begin
                    state <= ST_INPUT;
                    error <= 1'b1;
                end

            endcase
        end
    end

endmodule
