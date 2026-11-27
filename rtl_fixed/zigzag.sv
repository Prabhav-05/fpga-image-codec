
module zigzag_stream (
    input wire clk,
    input wire rst,

    // Input: Quantizer
    input wire valid_in,
    output wire ready_in,
    input wire signed [11:0] data_in,
    input wire last_in,

    // Output: RLE encoder
    output wire valid_out,
    input wire ready_out,
    output wire signed [11:0] data_out,
    output wire last_out,

    output wire busy,
    output reg overflow
);

    // -----------------------------------------
    // Two 64-coefficient block buffers
    // -----------------------------------------

    reg signed [11:0] bank0 [0:63];
    reg signed [11:0] bank1 [0:63];

    reg full0, full1;

    reg wr_bank;
    reg rd_bank;

    reg [5:0] wr_index;
    reg [5:0] rd_index;

    reg read_active;

    // -----------------------------------------
    // Zigzag address lookup
    // -----------------------------------------

    function [5:0] zigzag_addr;
        input [5:0] index;
        begin
            case (index)
                0:  zigzag_addr = 0;
                1:  zigzag_addr = 1;
                2:  zigzag_addr = 8;
                3:  zigzag_addr = 16;
                4:  zigzag_addr = 9;
                5:  zigzag_addr = 2;
                6:  zigzag_addr = 3;
                7:  zigzag_addr = 10;
                8:  zigzag_addr = 17;
                9:  zigzag_addr = 24;
                10: zigzag_addr = 32;
                11: zigzag_addr = 25;
                12: zigzag_addr = 18;
                13: zigzag_addr = 11;
                14: zigzag_addr = 4;
                15: zigzag_addr = 5;
                16: zigzag_addr = 12;
                17: zigzag_addr = 19;
                18: zigzag_addr = 26;
                19: zigzag_addr = 33;
                20: zigzag_addr = 40;
                21: zigzag_addr = 48;
                22: zigzag_addr = 41;
                23: zigzag_addr = 34;
                24: zigzag_addr = 27;
                25: zigzag_addr = 20;
                26: zigzag_addr = 13;
                27: zigzag_addr = 6;
                28: zigzag_addr = 7;
                29: zigzag_addr = 14;
                30: zigzag_addr = 21;
                31: zigzag_addr = 28;
                32: zigzag_addr = 35;
                33: zigzag_addr = 42;
                34: zigzag_addr = 49;
                35: zigzag_addr = 56;
                36: zigzag_addr = 57;
                37: zigzag_addr = 50;
                38: zigzag_addr = 43;
                39: zigzag_addr = 36;
                40: zigzag_addr = 29;
                41: zigzag_addr = 22;
                42: zigzag_addr = 15;
                43: zigzag_addr = 23;
                44: zigzag_addr = 30;
                45: zigzag_addr = 37;
                46: zigzag_addr = 44;
                47: zigzag_addr = 51;
                48: zigzag_addr = 58;
                49: zigzag_addr = 59;
                50: zigzag_addr = 52;
                51: zigzag_addr = 45;
                52: zigzag_addr = 38;
                53: zigzag_addr = 31;
                54: zigzag_addr = 39;
                55: zigzag_addr = 46;
                56: zigzag_addr = 53;
                57: zigzag_addr = 60;
                58: zigzag_addr = 61;
                59: zigzag_addr = 54;
                60: zigzag_addr = 47;
                61: zigzag_addr = 55;
                62: zigzag_addr = 62;
                63: zigzag_addr = 63;
                default: zigzag_addr = 0;
            endcase
        end
    endfunction

    // -----------------------------------------
    // Input and output handshaking
    // -----------------------------------------

    assign ready_in = wr_bank ? !full1 : !full0;
    assign busy = !ready_in;

    assign valid_out = read_active;
    assign last_out = read_active && (rd_index == 6'd63);

    wire [5:0] read_addr;
    assign read_addr = zigzag_addr(rd_index);

    assign data_out =
        rd_bank ? bank1[read_addr] : bank0[read_addr];

    wire write_fire;
    wire write_complete;
    wire read_fire;
    wire read_complete;

    assign write_fire = valid_in && ready_in;
    assign write_complete = write_fire && (wr_index == 6'd63);

    assign read_fire = read_active && ready_out;
    assign read_complete = read_fire && (rd_index == 6'd63);

    // Is the next reading bank already full?
    wire next_bank_full;

    assign next_bank_full = rd_bank ? full0 : full1;

    // Is the next reading bank being completed this cycle?
    wire next_bank_completed;

    assign next_bank_completed =
        write_complete && (wr_bank != rd_bank);

    // Is the current reading bank being completed this cycle?
    wire current_bank_completed;

    assign current_bank_completed =
        write_complete && (wr_bank == rd_bank);

    // -----------------------------------------
    // Buffer control and data transfer
    // -----------------------------------------

    always @(posedge clk) begin
        if (rst) begin
            wr_bank <= 1'b0;
            rd_bank <= 1'b0;

            wr_index <= 6'd0;
            rd_index <= 6'd0;

            full0 <= 1'b0;
            full1 <= 1'b0;

            read_active <= 1'b0;
            overflow <= 1'b0;
        end
        else begin

            // ---------------------------------
            // Write incoming row-major data
            // ---------------------------------

            if (write_fire) begin

                if (wr_bank == 1'b0)
                    bank0[wr_index] <= data_in;
                else
                    bank1[wr_index] <= data_in;

                // last_in must correspond to coefficient 63.
                if (last_in != (wr_index == 6'd63))
                    overflow <= 1'b1;

                if (wr_index == 6'd63) begin

                    if (wr_bank == 1'b0)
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

            // ---------------------------------
            // Start reading a completed block
            // ---------------------------------

            if (!read_active) begin

                if ((rd_bank == 1'b0 && full0) ||
                    (rd_bank == 1'b1 && full1) ||
                    current_bank_completed) begin

                    read_active <= 1'b1;
                    rd_index <= 6'd0;

                end
            end

            // ---------------------------------
            // Read in zigzag order
            // ---------------------------------

            else if (read_fire) begin

                if (rd_index == 6'd63) begin

                    // Release the completed buffer.
                    if (rd_bank == 1'b0)
                        full0 <= 1'b0;
                    else
                        full1 <= 1'b0;

                    rd_bank <= ~rd_bank;
                    rd_index <= 6'd0;

                    // Switch directly to the next block
                    // if it is already available.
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
