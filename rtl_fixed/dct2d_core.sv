// Share one 1-D engine between the eight row and eight column vectors.
module dct2d_core (
    input wire clk,
    input wire rst,
    input wire start,
    input wire signed [7:0] block_pixel [0:7][0:7],
    output reg signed [11:0] block_dct [0:7][0:7],
    output reg done
);
    reg active, column_pass;
    reg [3:0] issued;
    reg [2:0] received;

    reg signed [17:0] transpose [0:7][0:7];
    wire signed [17:0] vector_in [0:7];
    wire signed [17:0] vector_out [0:7];
    wire send_vector = active && !issued[3];
    wire vector_valid;

    genvar sample;
    generate for (sample = 0; sample < 8; sample = sample + 1) begin : VECTOR_INPUT
        wire signed [7:0] pixel = block_pixel[issued[2:0]][sample];
        assign vector_in[sample] = column_pass ? transpose[issued[2:0]][sample]
                                               : {{10{pixel[7]}}, pixel};
    end endgenerate

    dct vector_engine (
        .clk(clk), .rst(rst), .valid_in(send_vector), .column_in(column_pass),
        .in(vector_in), .valid_out(vector_valid), .X(vector_out)
    );

    integer i;
    always @(posedge clk) begin
        done <= 1'b0;
        if (rst) begin
            active <= 1'b0;
            column_pass <= 1'b0;
            issued <= 4'd0;
            received <= 3'd0;
        end
        else if (!active) begin
            if (start) begin
                active <= 1'b1;
                column_pass <= 1'b0;
                issued <= 4'd0;
                received <= 3'd0;
            end
        end
        else begin
            if (send_vector)
                issued <= issued + 4'd1;

            if (vector_valid) begin
                for (i = 0; i < 8; i = i + 1) begin
                    if (column_pass)
                        block_dct[i][received] <= vector_out[i][11:0];
                    else
                        transpose[i][received] <= vector_out[i];
                end

                received <= received + 3'd1;
                if (received == 3'd7) begin
                    if (column_pass) begin
                        active <= 1'b0;
                        done <= 1'b1;
                    end
                    else begin
                        column_pass <= 1'b1;
                        issued <= 4'd0;
                    end
                end
            end
        end
    end
endmodule
