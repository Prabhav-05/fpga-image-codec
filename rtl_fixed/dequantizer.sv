module dequantizer_stream (
    input wire clk,
    input wire rst,

    // Input: row-major quantized coefficients
    input wire valid_in,
    output wire ready_in,
    input wire signed [11:0] data_in,
    input wire last_in,
    input wire [1:0] Q_level,

    // Output: dequantized coefficients
    output reg valid_out,
    input wire ready_out,
    output reg signed [19:0] data_out,
    output reg last_out,

    output reg overflow
);

    // Quantization matrices recovered from the Q16 reciprocal
    // tables in quantizer_stream: Q = round(65536 / R).
    // Array ordering matches the quantizer's 8x8 packed table.
    reg [0:7][0:7][7:0] Q;

    reg [5:0] coeff_index;
    wire [2:0] q_row = coeff_index[5:3];
    wire [2:0] q_col = coeff_index[2:0];

    always @(*) begin
        case (Q_level)
            2'b00: Q = {   // IJG quality 8 (coarsest)
                8'd100, 8'd69, 8'd63, 8'd100, 8'd150, 8'd250, 8'd255, 8'd255,
                8'd75, 8'd75, 8'd88, 8'd119, 8'd163, 8'd255, 8'd255, 8'd255,
                8'd88, 8'd81, 8'd100, 8'd150, 8'd250, 8'd255, 8'd255, 8'd255,
                8'd88, 8'd106, 8'd138, 8'd181, 8'd255, 8'd255, 8'd255, 8'd255,
                8'd113, 8'd138, 8'd231, 8'd255, 8'd255, 8'd255, 8'd255, 8'd255,
                8'd150, 8'd219, 8'd255, 8'd255, 8'd255, 8'd255, 8'd255, 8'd255,
                8'd255, 8'd255, 8'd255, 8'd255, 8'd255, 8'd255, 8'd255, 8'd255,
                8'd255, 8'd255, 8'd255, 8'd255, 8'd255, 8'd255, 8'd255, 8'd255
            };
            2'b01: Q = {   // IJG quality 30
                8'd27, 8'd18, 8'd17, 8'd27, 8'd40, 8'd66, 8'd85, 8'd101,
                8'd20, 8'd20, 8'd23, 8'd32, 8'd43, 8'd96, 8'd100, 8'd91,
                8'd23, 8'd22, 8'd27, 8'd40, 8'd66, 8'd95, 8'd115, 8'd93,
                8'd23, 8'd28, 8'd37, 8'd48, 8'd85, 8'd144, 8'd133, 8'd103,
                8'd30, 8'd37, 8'd61, 8'd93, 8'd113, 8'd181, 8'd171, 8'd128,
                8'd40, 8'd58, 8'd91, 8'd106, 8'd134, 8'd173, 8'd188, 8'd153,
                8'd81, 8'd106, 8'd129, 8'd144, 8'd171, 8'd201, 8'd199, 8'd168,
                8'd120, 8'd153, 8'd158, 8'd163, 8'd186, 8'd166, 8'd171, 8'd164
            };
            2'b10: Q = {   // IJG quality 75
                8'd8, 8'd6, 8'd5, 8'd8, 8'd12, 8'd20, 8'd26, 8'd31,
                8'd6, 8'd6, 8'd7, 8'd10, 8'd13, 8'd29, 8'd30, 8'd28,
                8'd7, 8'd7, 8'd8, 8'd12, 8'd20, 8'd29, 8'd35, 8'd28,
                8'd7, 8'd9, 8'd11, 8'd15, 8'd26, 8'd44, 8'd40, 8'd31,
                8'd9, 8'd11, 8'd19, 8'd28, 8'd34, 8'd55, 8'd52, 8'd39,
                8'd12, 8'd18, 8'd28, 8'd32, 8'd41, 8'd52, 8'd57, 8'd46,
                8'd25, 8'd32, 8'd39, 8'd44, 8'd52, 8'd61, 8'd60, 8'd51,
                8'd36, 8'd46, 8'd48, 8'd49, 8'd56, 8'd50, 8'd52, 8'd50
            };
            2'b11: Q = {   // IJG quality 90 (finest)
                8'd3, 8'd2, 8'd2, 8'd3, 8'd5, 8'd8, 8'd10, 8'd12,
                8'd2, 8'd2, 8'd3, 8'd4, 8'd5, 8'd12, 8'd12, 8'd11,
                8'd3, 8'd3, 8'd3, 8'd5, 8'd8, 8'd11, 8'd14, 8'd11,
                8'd3, 8'd3, 8'd4, 8'd6, 8'd10, 8'd17, 8'd16, 8'd12,
                8'd4, 8'd4, 8'd7, 8'd11, 8'd14, 8'd22, 8'd21, 8'd15,
                8'd5, 8'd7, 8'd11, 8'd13, 8'd16, 8'd21, 8'd23, 8'd18,
                8'd10, 8'd13, 8'd16, 8'd17, 8'd21, 8'd24, 8'd24, 8'd20,
                8'd14, 8'd18, 8'd19, 8'd20, 8'd22, 8'd20, 8'd21, 8'd20
            };
            default: Q = {64{8'd1}};
        endcase
    end

    wire signed [8:0] q_value;
    assign q_value = {1'b0, Q[q_row][q_col]};

    wire signed [20:0] data_ext;
    wire signed [20:0] q_ext;
    wire signed [20:0] product;
    assign data_ext = {{9{data_in[11]}}, data_in};
    assign q_ext = {{12{1'b0}}, q_value};
    assign product = data_ext * q_ext;

    reg signed [20:0] product_s1;
    reg valid_s1;
    reg last_s1;

    wire stage2_ready;
    assign stage2_ready = !valid_out || ready_out;
    assign ready_in = !valid_s1 || stage2_ready;

    always @(posedge clk) begin
        if (rst) begin
            coeff_index <= 6'd0;
            product_s1 <= 21'sd0;
            valid_s1 <= 1'b0;
            last_s1 <= 1'b0;
            valid_out <= 1'b0;
            data_out <= 20'sd0;
            last_out <= 1'b0;
            overflow <= 1'b0;
        end
        else begin
            if (valid_in && ready_in) begin
                if (last_in != (coeff_index == 6'd63))
                    overflow <= 1'b1;
                if (last_in)
                    coeff_index <= 6'd0;
                else
                    coeff_index <= coeff_index + 6'd1;
            end

            if (ready_in) begin
                valid_s1 <= valid_in;
                if (valid_in) begin
                    product_s1 <= product;
                    last_s1 <= last_in;
                end
                else begin
                    last_s1 <= 1'b0;
                end
            end

            if (stage2_ready) begin
                valid_out <= valid_s1;
                if (valid_s1) begin
                    data_out <= product_s1[19:0];
                    last_out <= last_s1;
                    if (product_s1[20] != product_s1[19])
                        overflow <= 1'b1;
                end
                else begin
                    last_out <= 1'b0;
                end
            end
        end
    end
endmodule
