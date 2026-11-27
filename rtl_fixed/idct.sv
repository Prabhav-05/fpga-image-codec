module idct #(
    parameter IN_W = 40,
    parameter OUT_W = 56
)(
    input wire clk,
    input wire rst,

    // One vector contains eight frequency-domain coefficients.
    input wire valid_in,
    output wire ready_in,
    input wire signed [IN_W-1:0] X [7:0],

    // One vector contains eight spatial-domain samples.
    output reg valid_out,
    input wire ready_out,
    output reg signed [OUT_W-1:0] x [7:0]
);

    // Q1.15 coefficients for the orthonormal inverse DCT:
    // x[n] = sum(k=0..7) X[k] * C[k][n].
    function signed [15:0] c_q15;
        input [2:0] k;
        input [2:0] n;
        begin
            case (k)
                3'd0: c_q15 = 16'sd11585;
                3'd1: begin
                    case (n)
                        0:c_q15=16069; 1:c_q15=13623; 2:c_q15=9102; 3:c_q15=3196;
                        4:c_q15=-3196; 5:c_q15=-9102; 6:c_q15=-13623; 7:c_q15=-16069;
                        default:c_q15=16'sd0;
                    endcase
                end
                3'd2: begin
                    case (n)
                        0:c_q15=15137; 1:c_q15=6270; 2:c_q15=-6270; 3:c_q15=-15137;
                        4:c_q15=-15137; 5:c_q15=-6270; 6:c_q15=6270; 7:c_q15=15137;
                        default:c_q15=16'sd0;
                    endcase
                end
                3'd3: begin
                    case (n)
                        0:c_q15=13623; 1:c_q15=-3196; 2:c_q15=-16069; 3:c_q15=-9102;
                        4:c_q15=9102; 5:c_q15=16069; 6:c_q15=3196; 7:c_q15=-13623;
                        default:c_q15=16'sd0;
                    endcase
                end
                3'd4: begin
                    case (n)
                        0:c_q15=11585; 1:c_q15=-11585; 2:c_q15=-11585; 3:c_q15=11585;
                        4:c_q15=11585; 5:c_q15=-11585; 6:c_q15=-11585; 7:c_q15=11585;
                        default:c_q15=16'sd0;
                    endcase
                end
                3'd5: begin
                    case (n)
                        0:c_q15=9102; 1:c_q15=-16069; 2:c_q15=3196; 3:c_q15=13623;
                        4:c_q15=-13623; 5:c_q15=-3196; 6:c_q15=16069; 7:c_q15=-9102;
                        default:c_q15=16'sd0;
                    endcase
                end
                3'd6: begin
                    case (n)
                        0:c_q15=6270; 1:c_q15=-15137; 2:c_q15=15137; 3:c_q15=-6270;
                        4:c_q15=-6270; 5:c_q15=15137; 6:c_q15=-15137; 7:c_q15=6270;
                        default:c_q15=16'sd0;
                    endcase
                end
                3'd7: begin
                    case (n)
                        0:c_q15=3196; 1:c_q15=-9102; 2:c_q15=13623; 3:c_q15=-16069;
                        4:c_q15=16069; 5:c_q15=-13623; 6:c_q15=9102; 7:c_q15=-3196;
                        default:c_q15=16'sd0;
                    endcase
                end
                default: c_q15 = 16'sd0;
            endcase
        end
    endfunction


    reg signed [IN_W-1:0] input_s0 [7:0];
    wire signed [OUT_W-1:0] product_s2 [0:7][0:7];
    reg signed [OUT_W-1:0] pair_s3 [0:3][0:7];
    reg signed [OUT_W-1:0] half_s4 [0:1][0:7];
    reg [4:0] valid_pipe;

    // Stall all stages together so the output remains stable under backpressure.
    assign ready_in = !valid_out || ready_out;

    genvar k, n;
    generate
        for (k = 0; k < 8; k = k + 1) begin : TERM
            always @(posedge clk)
                if (ready_in)
                    input_s0[k] <= X[k];

            for (n = 0; n < 8; n = n + 1) begin : SAMPLE
                idct_product #(.IN_W(IN_W), .OUT_W(OUT_W), .COEFF(c_q15(k, n)))
                    multiply (.clk(clk), .advance(ready_in), .sample(input_s0[k]),
                              .product(product_s2[k][n]));
            end
        end
    endgenerate

    integer i, j;
    always @(posedge clk) begin
        if (rst) begin
            valid_pipe <= 5'b0;
            valid_out <= 1'b0;
            for (i = 0; i < 8; i = i + 1)
                x[i] <= {OUT_W{1'b0}};
        end else if (ready_in) begin
            valid_pipe <= {valid_pipe[3:0], valid_in};
            valid_out <= valid_pipe[4];
            for (i = 0; i < 8; i = i + 1) begin
                for (j = 0; j < 4; j = j + 1)
                    pair_s3[j][i] <= product_s2[2*j][i] + product_s2[2*j+1][i];
                for (j = 0; j < 2; j = j + 1)
                    half_s4[j][i] <= pair_s3[2*j][i] + pair_s3[2*j+1][i];
                x[i] <= half_s4[0][i] + half_s4[1][i];
            end
        end
    end
endmodule

module idct_product #(
    parameter IN_W = 40,
    parameter OUT_W = 56,
    parameter signed [15:0] COEFF = 0
) (
    input wire clk,
    input wire advance,
    input wire signed [IN_W-1:0] sample,
    output reg signed [OUT_W-1:0] product
);
    // DSP48E1 accepts a 25-bit signed operand. The low chunk has an
    // explicit zero sign bit and the high chunk carries the original sign.
    localparam LOW_W = (IN_W <= 25) ? IN_W - 1 : 24;
    localparam HIGH_W = IN_W - LOW_W;
    wire signed [LOW_W:0] low_bits = {1'b0, sample[LOW_W-1:0]};
    wire signed [HIGH_W-1:0] high_bits = sample[IN_W-1:LOW_W];
    (* use_dsp = "yes" *) reg signed [LOW_W+16:0] low_product;
    (* use_dsp = "yes" *) reg signed [HIGH_W+15:0] high_product;
    wire signed [OUT_W-1:0] low_extended = low_product;
    wire signed [OUT_W-1:0] high_extended = high_product;

    always @(posedge clk) begin
        if (advance) begin
            low_product <= low_bits * COEFF;
            high_product <= high_bits * COEFF;
            product <= low_extended + (high_extended <<< LOW_W);
        end
    end
endmodule
