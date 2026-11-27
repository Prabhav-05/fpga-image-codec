
module quantizer_stream (
    input wire clk,
    input wire rst,
    input wire valid_in,
    output wire ready_in,
    input wire signed [11:0] data_in,
    input wire last_in,
    input wire [1:0] Q_level,
    output reg valid_out,
    input wire ready_out,
    output reg signed [11:0] data_out,
    output reg last_out
);

    // -----------------------------------------
    // Reciprocal quantization table: R = round(65536 / Q), Q from the
    // standard JPEG luminance table scaled to IJG quality 8 / 30 / 75 / 90
    // -----------------------------------------

    reg [0:7][0:7][16:0] R;

    reg [5:0] coeff_index;
    reg [1:0] Q_level_reg;

    wire [1:0] selected_level;
    wire [2:0] row_idx;
    wire [2:0] col_idx;

    assign selected_level =
        (coeff_index == 0) ? Q_level : Q_level_reg;

    assign row_idx = coeff_index[5:3];
    assign col_idx = coeff_index[2:0];

    // -----------------------------------------
    // Reciprocal ROM
    // -----------------------------------------

    always @(*) begin
        case (selected_level)

            // Q_level = 00: IJG quality 8 (coarsest)
            2'b00: R = {
                17'd655, 17'd950, 17'd1040, 17'd655,
                17'd437, 17'd262, 17'd257, 17'd257,
                17'd874, 17'd874, 17'd745, 17'd551,
                17'd402, 17'd257, 17'd257, 17'd257,
                17'd745, 17'd809, 17'd655, 17'd437,
                17'd262, 17'd257, 17'd257, 17'd257,
                17'd745, 17'd618, 17'd475, 17'd362,
                17'd257, 17'd257, 17'd257, 17'd257,
                17'd580, 17'd475, 17'd284, 17'd257,
                17'd257, 17'd257, 17'd257, 17'd257,
                17'd437, 17'd299, 17'd257, 17'd257,
                17'd257, 17'd257, 17'd257, 17'd257,
                17'd257, 17'd257, 17'd257, 17'd257,
                17'd257, 17'd257, 17'd257, 17'd257,
                17'd257, 17'd257, 17'd257, 17'd257,
                17'd257, 17'd257, 17'd257, 17'd257
            };

            // Q_level = 01: IJG quality 30
            2'b01: R = {
                17'd2427, 17'd3641, 17'd3855, 17'd2427,
                17'd1638, 17'd993, 17'd771, 17'd649,
                17'd3277, 17'd3277, 17'd2849, 17'd2048,
                17'd1524, 17'd683, 17'd655, 17'd720,
                17'd2849, 17'd2979, 17'd2427, 17'd1638,
                17'd993, 17'd690, 17'd570, 17'd705,
                17'd2849, 17'd2341, 17'd1771, 17'd1365,
                17'd771, 17'd455, 17'd493, 17'd636,
                17'd2185, 17'd1771, 17'd1074, 17'd705,
                17'd580, 17'd362, 17'd383, 17'd512,
                17'd1638, 17'd1130, 17'd720, 17'd618,
                17'd489, 17'd379, 17'd349, 17'd428,
                17'd809, 17'd618, 17'd508, 17'd455,
                17'd383, 17'd326, 17'd329, 17'd390,
                17'd546, 17'd428, 17'd415, 17'd402,
                17'd352, 17'd395, 17'd383, 17'd400
            };

            // Q_level = 10: IJG quality 75
            2'b10: R = {
                17'd8192, 17'd10923, 17'd13107, 17'd8192,
                17'd5461, 17'd3277, 17'd2521, 17'd2114,
                17'd10923, 17'd10923, 17'd9362, 17'd6554,
                17'd5041, 17'd2260, 17'd2185, 17'd2341,
                17'd9362, 17'd9362, 17'd8192, 17'd5461,
                17'd3277, 17'd2260, 17'd1872, 17'd2341,
                17'd9362, 17'd7282, 17'd5958, 17'd4369,
                17'd2521, 17'd1489, 17'd1638, 17'd2114,
                17'd7282, 17'd5958, 17'd3449, 17'd2341,
                17'd1928, 17'd1192, 17'd1260, 17'd1680,
                17'd5461, 17'd3641, 17'd2341, 17'd2048,
                17'd1598, 17'd1260, 17'd1150, 17'd1425,
                17'd2621, 17'd2048, 17'd1680, 17'd1489,
                17'd1260, 17'd1074, 17'd1092, 17'd1285,
                17'd1820, 17'd1425, 17'd1365, 17'd1337,
                17'd1170, 17'd1311, 17'd1260, 17'd1311
            };

            // Q_level = 11: IJG quality 90 (finest)
            2'b11: R = {
                17'd21845, 17'd32768, 17'd32768, 17'd21845,
                17'd13107, 17'd8192, 17'd6554, 17'd5461,
                17'd32768, 17'd32768, 17'd21845, 17'd16384,
                17'd13107, 17'd5461, 17'd5461, 17'd5958,
                17'd21845, 17'd21845, 17'd21845, 17'd13107,
                17'd8192, 17'd5958, 17'd4681, 17'd5958,
                17'd21845, 17'd21845, 17'd16384, 17'd10923,
                17'd6554, 17'd3855, 17'd4096, 17'd5461,
                17'd16384, 17'd16384, 17'd9362, 17'd5958,
                17'd4681, 17'd2979, 17'd3121, 17'd4369,
                17'd13107, 17'd9362, 17'd5958, 17'd5041,
                17'd4096, 17'd3121, 17'd2849, 17'd3641,
                17'd6554, 17'd5041, 17'd4096, 17'd3855,
                17'd3121, 17'd2731, 17'd2731, 17'd3277,
                17'd4681, 17'd3641, 17'd3449, 17'd3277,
                17'd2979, 17'd3277, 17'd3121, 17'd3277
            };

            default: R = {64{17'd65536}};

        endcase
    end

    // -----------------------------------------
    // Reciprocal lookup and multiplication
    // -----------------------------------------

    wire signed [17:0] reciprocal;

    assign reciprocal = {1'b0, R[row_idx][col_idx]};

    wire signed [29:0] data_ext;
    wire signed [29:0] recip_ext;

    assign data_ext = {{18{data_in[11]}}, data_in};
    assign recip_ext = {{12{1'b0}}, reciprocal};

    reg signed [29:0] product_s1;
    reg valid_s1;
    reg last_s1;

    // -----------------------------------------
    // Rounding
    // -----------------------------------------

    wire signed [30:0] rounded_product;

    assign rounded_product =
        {product_s1[29], product_s1} + 31'sd32768;

    // -----------------------------------------
    // Pipeline handshaking
    // -----------------------------------------

    wire stage2_ready;

    assign stage2_ready = !valid_out || ready_out;
    assign ready_in = !valid_s1 || stage2_ready;

    // -----------------------------------------
    // Pipeline registers
    // -----------------------------------------

    always @(posedge clk) begin
        if (rst) begin
            coeff_index <= 6'd0;
            Q_level_reg <= 2'b00;

            product_s1 <= 30'sd0;
            valid_s1 <= 1'b0;
            last_s1 <= 1'b0;

            data_out <= 12'sd0;
            valid_out <= 1'b0;
            last_out <= 1'b0;
        end
        else begin

            // Update coefficient position on input handshake.
            if (valid_in && ready_in) begin
                if (coeff_index == 0)
                    Q_level_reg <= Q_level;

                if (last_in)
                    coeff_index <= 6'd0;
                else
                    coeff_index <= coeff_index + 6'd1;
            end

            // Stage 1: multiplication.
            if (ready_in) begin
                valid_s1 <= valid_in;

                if (valid_in) begin
                    product_s1 <= data_ext * recip_ext;
                    last_s1 <= last_in;
                end
                else begin
                    last_s1 <= 1'b0;
                end
            end

            // Stage 2: rounding and scaling.
            if (stage2_ready) begin
                valid_out <= valid_s1;

                if (valid_s1) begin
                    data_out <= rounded_product >>> 16;
                    last_out <= last_s1;
                end
                else begin
                    last_out <= 1'b0;
                end
            end
        end
    end

endmodule
