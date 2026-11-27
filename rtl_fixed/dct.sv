// Pipelined 8-point butterfly. The pass bit selects the fixed-point
// rounding and shift for the row or column pass.
module dct (
    input wire clk,
    input wire rst,
    input wire valid_in,
    input wire column_in,
    input wire signed [17:0] in [0:7],
    output wire valid_out,
    output wire signed [17:0] X [0:7]
);
    reg [5:0] valid_pipe, column_pipe;
    assign valid_out = valid_pipe[5];

    always @(posedge clk) begin
        if (rst) valid_pipe <= 6'd0;
        else valid_pipe <= {valid_pipe[4:0], valid_in};
        column_pipe <= {column_pipe[4:0], column_in};
    end

    reg signed [18:0] s [0:3];
    reg signed [18:0] d [0:3];
    reg signed [19:0] p [0:1];
    reg signed [19:0] q [0:1];
    reg signed [20:0] v [0:3];

    integer i;
    always @(posedge clk) begin
        for (i = 0; i < 4; i = i + 1) begin
            s[i] <= in[i] + in[7-i];
            d[i] <= in[i] - in[7-i];
        end
        p[0] <= d[0] + d[3];
        p[1] <= d[1] + d[2];
        q[0] <= d[0] - d[3];
        q[1] <= d[1] - d[2];
        v[0] <= (s[0] + s[3]) + (s[1] + s[2]);
        v[1] <= s[1] - s[2];
        v[2] <= s[0] - s[3];
        v[3] <= (s[0] + s[3]) - (s[1] + s[2]);
    end

    // The widest retained result is the 12-bit column output shifted by
    // 21 bits. Bits above bit 32 cannot affect any rounded output slice.
    reg signed [32:0] product [0:7][0:3];
    reg signed [32:0] pair0 [0:7];
    reg signed [32:0] pair1 [0:7];

    always @(posedge clk) begin
        product[0][0] <= 17'sd11585 * v[0];
        product[2][0] <= 17'sd30274 * v[2];
        product[2][1] <= 17'sd12540 * v[1];
        product[4][0] <= 17'sd11585 * v[3];
        product[6][0] <= 17'sd12540 * v[2];
        product[6][1] <= 17'sd30274 * v[1];
        product[1][0] <= 17'sd38531 * p[0];
        product[1][1] <= 17'sd25745 * q[0];
        product[1][2] <= 17'sd45451 * p[1];
        product[1][3] <= 17'sd9041  * q[1];
        product[3][0] <= 17'sd9041  * p[0];
        product[3][1] <= 17'sd45451 * q[0];
        product[3][2] <= 17'sd38531 * p[1];
        product[3][3] <= 17'sd25745 * q[1];
        product[5][0] <= 17'sd45451 * p[0];
        product[5][1] <= 17'sd9041  * q[0];
        product[5][2] <= 17'sd25745 * p[1];
        product[5][3] <= 17'sd38531 * q[1];
        product[7][0] <= 17'sd25745 * p[0];
        product[7][1] <= 17'sd38531 * q[0];
        product[7][2] <= 17'sd9041  * p[1];
        product[7][3] <= 17'sd45451 * q[1];

        pair0[0] <= product[0][0];
        pair1[0] <= 0;
        pair0[2] <= product[2][0] + product[2][1];
        pair1[2] <= 0;
        pair0[4] <= product[4][0];
        pair1[4] <= 0;
        pair0[6] <= product[6][0] - product[6][1];
        pair1[6] <= 0;
        pair0[1] <= product[1][0] + product[1][1];
        pair1[1] <= product[1][2] + product[1][3];
        pair0[3] <= product[3][0] + product[3][1];
        pair1[3] <= -product[3][2] + product[3][3];
        pair0[5] <= product[5][0] - product[5][1];
        pair1[5] <= -product[5][2] - product[5][3];
        pair0[7] <= -product[7][0] + product[7][1];
        pair1[7] <= product[7][2] - product[7][3];
    end

    genvar k;
    generate for (k = 0; k < 8; k = k + 1) begin : ROUND_COEFFICIENT
        localparam BASE_SHIFT = (k == 0 || k == 4) ? 15 : ((k % 2) ? 17 : 16);
        localparam ROW_SHIFT = BASE_SHIFT - 4;
        localparam COL_SHIFT = BASE_SHIFT + 4;
        localparam [32:0] ROW_ROUND = 33'd1 << (ROW_SHIFT - 1);
        localparam [32:0] COL_ROUND = 33'd1 << (COL_SHIFT - 1);
        reg [32:0] sum, rounded;

        always @(posedge clk) begin
            sum <= pair0[k] + pair1[k];
            rounded <= sum + (column_pipe[4] ? COL_ROUND : ROW_ROUND);
        end

        wire signed [11:0] column_value = rounded[COL_SHIFT +: 12];
        assign X[k] = column_pipe[5] ? {{6{column_value[11]}}, column_value}
                                     : rounded[ROW_SHIFT +: 18];
    end endgenerate
endmodule
