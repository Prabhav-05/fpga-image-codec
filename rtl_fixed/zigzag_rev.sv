module zigzag_rev_stream (
    input wire clk,
    input wire rst,

    // Input: decoded zigzag-order coefficients
    input wire valid_in,
    output wire ready_in,
    input wire signed [11:0] data_in,
    input wire last_in,
    input wire [1:0] Q_level_in,

    // Output: row-major coefficients
    output wire valid_out,
    input wire ready_out,
    output wire signed [11:0] data_out,
    output wire last_out,
    output wire [1:0] Q_level_out,

    output wire busy,
    output reg overflow
);

    reg signed [11:0] bank0 [0:63];
    reg signed [11:0] bank1 [0:63];
    reg [1:0] bank0_q;
    reg [1:0] bank1_q;

    reg full0, full1;
    reg wr_bank, rd_bank;
    reg [5:0] wr_index, rd_index;
    reg read_active;

    function [5:0] zigzag_addr;
        input [5:0] index;
        begin
            case (index)
                0:zigzag_addr=0;   1:zigzag_addr=1;   2:zigzag_addr=8;   3:zigzag_addr=16;
                4:zigzag_addr=9;   5:zigzag_addr=2;   6:zigzag_addr=3;   7:zigzag_addr=10;
                8:zigzag_addr=17;  9:zigzag_addr=24;  10:zigzag_addr=32; 11:zigzag_addr=25;
                12:zigzag_addr=18; 13:zigzag_addr=11; 14:zigzag_addr=4;  15:zigzag_addr=5;
                16:zigzag_addr=12; 17:zigzag_addr=19; 18:zigzag_addr=26; 19:zigzag_addr=33;
                20:zigzag_addr=40; 21:zigzag_addr=48; 22:zigzag_addr=41; 23:zigzag_addr=34;
                24:zigzag_addr=27; 25:zigzag_addr=20; 26:zigzag_addr=13; 27:zigzag_addr=6;
                28:zigzag_addr=7;  29:zigzag_addr=14; 30:zigzag_addr=21; 31:zigzag_addr=28;
                32:zigzag_addr=35; 33:zigzag_addr=42; 34:zigzag_addr=49; 35:zigzag_addr=56;
                36:zigzag_addr=57; 37:zigzag_addr=50; 38:zigzag_addr=43; 39:zigzag_addr=36;
                40:zigzag_addr=29; 41:zigzag_addr=22; 42:zigzag_addr=15; 43:zigzag_addr=23;
                44:zigzag_addr=30; 45:zigzag_addr=37; 46:zigzag_addr=44; 47:zigzag_addr=51;
                48:zigzag_addr=58; 49:zigzag_addr=59; 50:zigzag_addr=52; 51:zigzag_addr=45;
                52:zigzag_addr=38; 53:zigzag_addr=31; 54:zigzag_addr=39; 55:zigzag_addr=46;
                56:zigzag_addr=53; 57:zigzag_addr=60; 58:zigzag_addr=61; 59:zigzag_addr=54;
                60:zigzag_addr=47; 61:zigzag_addr=55; 62:zigzag_addr=62; 63:zigzag_addr=63;
                default:zigzag_addr=0;
            endcase
        end
    endfunction

    assign ready_in = wr_bank ? !full1 : !full0;
    assign busy = !ready_in;
    assign valid_out = read_active;
    assign last_out = read_active && (rd_index == 6'd63);
    assign data_out = rd_bank ? bank1[rd_index] : bank0[rd_index];
    assign Q_level_out = rd_bank ? bank1_q : bank0_q;

    wire write_fire = valid_in && ready_in;
    wire write_complete = write_fire && (wr_index == 6'd63);
    wire read_fire = read_active && ready_out;
    wire read_complete = read_fire && (rd_index == 6'd63);
    wire next_bank_full = rd_bank ? full0 : full1;
    wire next_bank_completed = write_complete && (wr_bank != rd_bank);
    wire current_bank_completed = write_complete && (wr_bank == rd_bank);

    always @(posedge clk) begin
        if (rst) begin
            wr_bank <= 1'b0;
            rd_bank <= 1'b0;
            wr_index <= 6'd0;
            rd_index <= 6'd0;
            full0 <= 1'b0;
            full1 <= 1'b0;
            bank0_q <= 2'b00;
            bank1_q <= 2'b00;
            read_active <= 1'b0;
            overflow <= 1'b0;
        end
        else begin
            // Store incoming zigzag coefficient at its row-major address.
            if (write_fire) begin
                if (!wr_bank)
                    bank0[zigzag_addr(wr_index)] <= data_in;
                else
                    bank1[zigzag_addr(wr_index)] <= data_in;

                if (wr_index == 6'd0) begin
                    if (!wr_bank)
                        bank0_q <= Q_level_in;
                    else
                        bank1_q <= Q_level_in;
                end

                if (last_in != (wr_index == 6'd63))
                    overflow <= 1'b1;

                if (wr_index == 6'd63) begin
                    if (!wr_bank)
                        full0 <= 1'b1;
                    else
                        full1 <= 1'b1;
                    wr_bank <= ~wr_bank;
                    wr_index <= 6'd0;
                end
                else begin
                    wr_index <= wr_index + 6'd1;
                end
            end

            // Start reading a complete block.
            if (!read_active) begin
                if ((rd_bank == 1'b0 && full0) ||
                    (rd_bank == 1'b1 && full1) ||
                    current_bank_completed) begin
                    read_active <= 1'b1;
                    rd_index <= 6'd0;
                end
            end
            // Read row-major coefficients.
            else if (read_fire) begin
                if (rd_index == 6'd63) begin
                    if (!rd_bank)
                        full0 <= 1'b0;
                    else
                        full1 <= 1'b0;

                    rd_bank <= ~rd_bank;
                    rd_index <= 6'd0;

                    if (next_bank_full || next_bank_completed)
                        read_active <= 1'b1;
                    else
                        read_active <= 1'b0;
                end
                else begin
                    rd_index <= rd_index + 6'd1;
                end
            end
        end
    end
endmodule
