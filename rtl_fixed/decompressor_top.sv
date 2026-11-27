module decompressor_top (
    input wire clk,
    input wire rst,

    input wire start,
    output wire image_ready,

    // Native synchronous-read interface for compressed-data BRAM Port B.
    // Assumes comp_bram_dout updates one clock after comp_bram_en/address.
    output wire comp_bram_en,
    output reg [16:0] comp_bram_addr,
    input wire [31:0] comp_bram_dout,

    // Reconstructed 256x256 grayscale image.
    output reg [7:0] image [0:255][0:255],

    output wire busy,
    output wire done,
    output wire overflow
);
    wire pix_we;
    wire [15:0] pix_addr;
    wire [7:0] pix_data;

    decompressor_bram u_codec (
        .clk(clk), .rst(rst), .start(start), .image_ready(image_ready),
        .comp_bram_en(comp_bram_en), .comp_bram_addr(comp_bram_addr),
        .comp_bram_dout(comp_bram_dout), .pix_we(pix_we),
        .pix_addr(pix_addr), .pix_data(pix_data),
        .busy(busy), .done(done), .overflow(overflow)
    );

    always @(posedge clk)
        if (pix_we) image[pix_addr[15:8]][pix_addr[7:0]] <= pix_data;
endmodule

module decompressor_bram (
    input wire clk,
    input wire rst,

    input wire start,
    output wire image_ready,

    // Native synchronous-read interface for compressed-data BRAM Port B.
    // Assumes comp_bram_dout updates one clock after comp_bram_en/address.
    output reg comp_bram_en,
    output reg [16:0] comp_bram_addr,
    input wire [31:0] comp_bram_dout,

    output wire pix_we,
    output wire [15:0] pix_addr,
    output wire [7:0] pix_data,

    output wire busy,
    output reg done,
    output wire overflow
);

    // Header format written by compressor_top:
    // Address 0: {24'h434F4D, 6'd1, Q_level}
    // Address 1: 32'd1024 (number of 8x8 blocks)
    // Address 2 onward: 19-bit RLE tokens in bits [18:0].
    localparam [23:0] HEADER_MAGIC = 24'h434F4D;
    localparam [5:0] HEADER_VERSION = 6'd1;
    localparam [31:0] IMAGE_BLOCK_COUNT = 32'd1024;

    localparam ST_IDLE       = 4'd0;
    localparam ST_HDR0_REQ   = 4'd1;
    localparam ST_HDR0_WAIT  = 4'd2;
    localparam ST_HDR1_REQ   = 4'd3;
    localparam ST_HDR1_WAIT  = 4'd4;
    localparam ST_TOKEN_REQ  = 4'd5;
    localparam ST_TOKEN_WAIT = 4'd6;
    localparam ST_TOKEN_SEND = 4'd7;
    localparam ST_WAIT_IMAGE = 4'd8;

    reg [3:0] read_state;
    reg image_active;
    reg start_d;
    reg [1:0] image_q_level;
    reg [10:0] blocks_remaining;
    reg [16:0] token_read_addr;
    reg [18:0] token_buffer;
    reg token_buffer_valid;

    reg header_error;
    reg token_format_error;
    reg image_framing_error;

    assign image_ready = (read_state == ST_IDLE) && !image_active;
    assign busy = !image_ready;

    wire start_accept = start && !start_d && image_ready && !rst;
    wire pipeline_rst = rst || start_accept;

    // -----------------------------------------
    // BRAM synchronous read control
    // -----------------------------------------

    always @(*) begin
        comp_bram_en = 1'b0;
        comp_bram_addr = 17'd0;

        case (read_state)
            ST_HDR0_REQ: begin
                comp_bram_en = 1'b1;
                comp_bram_addr = 17'd0;
            end
            ST_HDR1_REQ: begin
                comp_bram_en = 1'b1;
                comp_bram_addr = 17'd1;
            end
            ST_TOKEN_REQ: begin
                comp_bram_en = 1'b1;
                comp_bram_addr = token_read_addr;
            end
            default: begin
                comp_bram_en = 1'b0;
            end
        endcase
    end

    // -----------------------------------------
    // RLE decoder input stream
    // -----------------------------------------

    wire rle_ready;
    wire rle_valid;
    wire signed [11:0] rle_data;
    wire rle_last;
    wire [1:0] rle_q_level;
    wire rle_busy;
    wire rle_error;
    wire rle_ready_rev;
    wire token_fire = token_buffer_valid && rle_ready;

    rle_decoder_stream rle_decoder (
        .clk(clk),
        .rst(pipeline_rst),
        .valid_in(token_buffer_valid),
        .ready_in(rle_ready),
        .token_in(token_buffer),
        .Q_level_in(image_q_level),
        .valid_out(rle_valid),
        .ready_out(rle_ready_rev),
        .data_out(rle_data),
        .last_out(rle_last),
        .Q_level_out(rle_q_level),
        .busy(rle_busy),
        .error(rle_error)
    );

    // -----------------------------------------
    // Reverse zigzag
    // -----------------------------------------

    wire rev_valid;
    wire rev_ready;
    wire signed [11:0] rev_data;
    wire rev_last;
    wire [1:0] rev_q_level;
    wire rev_busy;
    wire rev_overflow;

    zigzag_rev_stream reverse_zigzag (
        .clk(clk),
        .rst(pipeline_rst),
        .valid_in(rle_valid),
        .ready_in(rle_ready_rev),
        .data_in(rle_data),
        .last_in(rle_last),
        .Q_level_in(rle_q_level),
        .valid_out(rev_valid),
        .ready_out(rev_ready),
        .data_out(rev_data),
        .last_out(rev_last),
        .Q_level_out(rev_q_level),
        .busy(rev_busy),
        .overflow(rev_overflow)
    );

    // -----------------------------------------
    // Dequantizer
    // -----------------------------------------

    wire dequant_valid;
    wire dequant_ready;
    wire signed [19:0] dequant_data;
    wire dequant_last;
    wire dequant_overflow;
    wire idct_ready;

    dequantizer_stream dequantizer (
        .clk(clk),
        .rst(pipeline_rst),
        .valid_in(rev_valid),
        .ready_in(rev_ready),
        .data_in(rev_data),
        .last_in(rev_last),
        .Q_level(rev_q_level),
        .valid_out(dequant_valid),
        .ready_out(idct_ready),
        .data_out(dequant_data),
        .last_out(dequant_last),
        .overflow(dequant_overflow)
    );

    // -----------------------------------------
    // 2D IDCT streaming stage
    // -----------------------------------------

    wire idct_pixel_valid;
    wire [7:0] idct_pixel_data;
    wire idct_pixel_last;
    wire idct_busy;
    wire idct_done;
    wire idct_overflow;

    idct2d_stream idct_stream (
        .clk(clk),
        .rst(pipeline_rst),
        .valid_in(dequant_valid),
        .ready_in(idct_ready),
        .data_in(dequant_data),
        .last_in(dequant_last),
        .valid_out(idct_pixel_valid),
        .ready_out(1'b1),
        .data_out(idct_pixel_data),
        .last_out(idct_pixel_last),
        .busy(idct_busy),
        .done(idct_done),
        .overflow(idct_overflow)
    );

    // -----------------------------------------
    // Image output coordinates
    // -----------------------------------------

    reg [4:0] block_row;
    reg [4:0] block_col;
    reg [2:0] pixel_row;
    reg [2:0] pixel_col;

    assign pix_we = idct_pixel_valid && !rst;
    assign pix_addr = {block_row, pixel_row, block_col, pixel_col};
    assign pix_data = idct_pixel_data;

    // -----------------------------------------
    // Image/header/token reader controller
    // -----------------------------------------

    always @(posedge clk) begin
        if (rst) begin
            read_state <= ST_IDLE;
            image_active <= 1'b0;
            start_d <= 1'b0;
            image_q_level <= 2'b00;
            blocks_remaining <= 11'd0;
            token_read_addr <= 17'd2;
            token_buffer <= 19'd0;
            token_buffer_valid <= 1'b0;
            header_error <= 1'b0;
            token_format_error <= 1'b0;
            image_framing_error <= 1'b0;
            block_row <= 5'd0;
            block_col <= 5'd0;
            pixel_row <= 3'd0;
            pixel_col <= 3'd0;
            done <= 1'b0;
        end
        else begin
            done <= 1'b0;
            start_d <= start;

            if (start_accept) begin
                read_state <= ST_HDR0_REQ;
                image_active <= 1'b1;
                image_q_level <= 2'b00;
                blocks_remaining <= 11'd0;
                token_read_addr <= 17'd2;
                token_buffer <= 19'd0;
                token_buffer_valid <= 1'b0;
                header_error <= 1'b0;
                token_format_error <= 1'b0;
                image_framing_error <= 1'b0;
                block_row <= 5'd0;
                block_col <= 5'd0;
                pixel_row <= 3'd0;
                pixel_col <= 3'd0;
            end
            else begin
                // BRAM requests and responses. The BRAM is assumed to have
                // one-cycle synchronous read latency.
                case (read_state)
                    ST_IDLE: begin
                    end

                    ST_HDR0_REQ: begin
                        read_state <= ST_HDR0_WAIT;
                    end

                    ST_HDR0_WAIT: begin
                        if (comp_bram_dout[31:2] ==
                            {HEADER_MAGIC, HEADER_VERSION}) begin
                            image_q_level <= comp_bram_dout[1:0];
                            read_state <= ST_HDR1_REQ;
                        end
                        else begin
                            header_error <= 1'b1;
                            image_active <= 1'b0;
                            read_state <= ST_IDLE;
                        end
                    end

                    ST_HDR1_REQ: begin
                        read_state <= ST_HDR1_WAIT;
                    end

                    ST_HDR1_WAIT: begin
                        if (comp_bram_dout == IMAGE_BLOCK_COUNT) begin
                            blocks_remaining <= 11'd1024;
                            token_read_addr <= 17'd2;
                            read_state <= ST_TOKEN_REQ;
                        end
                        else begin
                            header_error <= 1'b1;
                            image_active <= 1'b0;
                            read_state <= ST_IDLE;
                        end
                    end

                    ST_TOKEN_REQ: begin
                        read_state <= ST_TOKEN_WAIT;
                    end

                    ST_TOKEN_WAIT: begin
                        token_buffer <= comp_bram_dout[18:0];
                        token_buffer_valid <= 1'b1;
                        if (comp_bram_dout[31:19] != 13'd0)
                            token_format_error <= 1'b1;
                        read_state <= ST_TOKEN_SEND;
                    end

                    ST_TOKEN_SEND: begin
                        if (token_fire) begin
                            token_buffer_valid <= 1'b0;

                            if (token_buffer[18:17] == 2'b10) begin
                                if (blocks_remaining == 11'd1) begin
                                    blocks_remaining <= 11'd0;
                                    read_state <= ST_WAIT_IMAGE;
                                end
                                else if (blocks_remaining > 11'd1) begin
                                    blocks_remaining <= blocks_remaining - 11'd1;
                                    token_read_addr <= token_read_addr + 17'd1;
                                    read_state <= ST_TOKEN_REQ;
                                end
                                else begin
                                    header_error <= 1'b1;
                                    read_state <= ST_WAIT_IMAGE;
                                end
                            end
                            else begin
                                token_read_addr <= token_read_addr + 17'd1;
                                read_state <= ST_TOKEN_REQ;
                            end
                        end
                    end

                    ST_WAIT_IMAGE: begin
                        // Wait for the final reconstructed pixel below.
                    end

                    default: begin
                        header_error <= 1'b1;
                        image_active <= 1'b0;
                        read_state <= ST_IDLE;
                    end
                endcase

                if (pix_we) begin
                    if (idct_pixel_last !==
                        ((pixel_row == 3'd7) && (pixel_col == 3'd7)))
                        image_framing_error <= 1'b1;

                    if (pixel_col != 3'd7) begin
                        pixel_col <= pixel_col + 3'd1;
                    end
                    else begin
                        pixel_col <= 3'd0;
                        if (pixel_row != 3'd7) begin
                            pixel_row <= pixel_row + 3'd1;
                        end
                        else begin
                            pixel_row <= 3'd0;
                            if (block_col != 5'd31) begin
                                block_col <= block_col + 5'd1;
                            end
                            else begin
                                block_col <= 5'd0;
                                if (block_row != 5'd31) begin
                                    block_row <= block_row + 5'd1;
                                end
                                else begin
                                    image_active <= 1'b0;
                                    read_state <= ST_IDLE;
                                    done <= 1'b1;
                                end
                            end
                        end
                    end
                end
            end
        end
    end

    assign overflow = header_error | token_format_error |
                      rle_error | rev_overflow |
                      dequant_overflow | idct_overflow |
                      image_framing_error;

endmodule
