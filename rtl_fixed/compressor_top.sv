module compressor_top (
    input wire clk,
    input wire rst,

    // Complete 256x256 grayscale image. Keep unchanged until done.
    input wire [7:0] image [0:255][0:255],
    input wire start,
    output wire image_ready,
    input wire [1:0] Q_level,

    // Native write interface for the compressed-data BRAM Port A.
    // 32-bit words; each 19-bit token occupies bits [18:0].
    output wire comp_bram_en,
    output wire [3:0] comp_bram_we,
    output wire [16:0] comp_bram_addr,
    output wire [31:0] comp_bram_din,

    output wire busy,
    output wire done,
    output wire overflow
);
    wire [15:0] pixel_addr;

    compressor_bram u_codec (
        .clk(clk), .rst(rst), .start(start), .image_ready(image_ready),
        .Q_level(Q_level), .pixel_addr(pixel_addr),
        .pixel_data(image[pixel_addr[15:8]][pixel_addr[7:0]]),
        .comp_bram_en(comp_bram_en), .comp_bram_we(comp_bram_we),
        .comp_bram_addr(comp_bram_addr), .comp_bram_din(comp_bram_din),
        .busy(busy), .done(done), .overflow(overflow)
    );
endmodule

module compressor_bram #(parameter SYNC_IMAGE = 0) (
    input wire clk,
    input wire rst,

    output wire [15:0] pixel_addr,
    input wire [7:0] pixel_data,
    input wire start,
    output wire image_ready,
    input wire [1:0] Q_level,

    // Native write interface for the compressed-data BRAM Port A.
    // 32-bit words; each 19-bit token occupies bits [18:0].
    output reg comp_bram_en,
    output reg [3:0] comp_bram_we,
    output reg [16:0] comp_bram_addr,
    output reg [31:0] comp_bram_din,

    output wire busy,
    output reg done,
    output wire overflow
);

    // Compressed image memory map:
    // Address 0: {24'h434F4D, 6'd1, Q_level}
    // Address 1: number of 8x8 blocks (1024)
    // Address 2 onward: 19-bit RLE tokens in bits [18:0]
    localparam [23:0] HEADER_MAGIC = 24'h434F4D;
    localparam [5:0] HEADER_VERSION = 6'd1;
    localparam [31:0] IMAGE_BLOCK_COUNT = 32'd1024;
    localparam [16:0] MAX_TOKEN_COUNT = 17'd66560;

    localparam WR_IDLE   = 2'd0;
    localparam WR_HDR0   = 2'd1;
    localparam WR_HDR1   = 2'd2;
    localparam WR_TOKENS = 2'd3;

    reg [1:0] write_state;
    reg image_active;
    reg image_input_done;
    reg start_d;
    reg [1:0] image_q_level;
    reg [16:0] token_write_addr;
    reg [16:0] token_count;
    reg [10:0] eob_count; // Number of completed 8x8 blocks (0..1024)
    reg writer_error;

    assign image_ready = (write_state == WR_IDLE) &&
                         !image_active && !image_input_done;
    assign busy = !image_ready;

    wire start_accept = start && !start_d && image_ready && !rst;
    // FIX (R4): restart the pipeline on every new image, like decompressor_top,
    // so the RLE encoder's DC predictor starts from 0 for every image.
    wire pipeline_rst = rst || start_accept;

    // -----------------------------------------
    // Image and 8x8 block scanner
    // -----------------------------------------

    reg [15:0] pixel_index;
    wire dct_pixel_valid = image_active;
    wire dct_pixel_ready;
    wire pixel_fire = dct_pixel_valid && dct_pixel_ready;
    wire dct_pixel_last = &pixel_index[5:0];

    // Request the next pixel on the same edge that consumes the current
    // pixel. While stalled, keep the address and synchronous BRAM data stable.
    wire [15:0] read_index = pixel_index + ((SYNC_IMAGE && pixel_fire) ? 16'd1 : 16'd0);
    assign pixel_addr = {read_index[15:11], read_index[5:3],
                         read_index[10:6], read_index[2:0]};

    // -----------------------------------------
    // DCT -> Quantizer
    // -----------------------------------------

    wire dct_valid;
    wire dct_ready;
    wire signed [11:0] dct_data;
    wire dct_last;
    wire [1:0] dct_q_level;
    wire dct_busy;
    wire dct_done;
    wire dct_overflow;

    dct2d_stream dct_stage (
        .clk(clk),
        .rst(pipeline_rst),
        .valid_in(dct_pixel_valid),
        .ready_in(dct_pixel_ready),
        .pixel_in(pixel_data),
        .last_in(dct_pixel_last),
        .Q_level_in(image_q_level),
        .valid_out(dct_valid),
        .ready_out(dct_ready),
        .data_out(dct_data),
        .last_out(dct_last),
        .Q_level_out(dct_q_level),
        .busy(dct_busy),
        .done(dct_done),
        .overflow(dct_overflow)
    );

    // -----------------------------------------
    // Quantizer -> Zigzag
    // -----------------------------------------

    wire quant_valid;
    wire quant_ready;
    wire signed [11:0] quant_data;
    wire quant_last;

    quantizer_stream quant_stage (
        .clk(clk),
        .rst(pipeline_rst),
        .valid_in(dct_valid),
        .ready_in(dct_ready),
        .data_in(dct_data),
        .last_in(dct_last),
        .Q_level(dct_q_level),
        .valid_out(quant_valid),
        .ready_out(quant_ready),
        .data_out(quant_data),
        .last_out(quant_last)
    );

    // -----------------------------------------
    // Zigzag -> RLE
    // -----------------------------------------

    wire zigzag_valid;
    wire zigzag_ready;
    wire signed [11:0] zigzag_data;
    wire zigzag_last;
    wire zigzag_busy;
    wire zigzag_overflow;

    zigzag_stream zigzag_stage (
        .clk(clk),
        .rst(pipeline_rst),
        .valid_in(quant_valid),
        .ready_in(quant_ready),
        .data_in(quant_data),
        .last_in(quant_last),
        .valid_out(zigzag_valid),
        .ready_out(zigzag_ready),
        .data_out(zigzag_data),
        .last_out(zigzag_last),
        .busy(zigzag_busy),
        .overflow(zigzag_overflow)
    );

    // -----------------------------------------
    // RLE encoder
    // -----------------------------------------

    wire encoded_valid;
    wire encoded_ready;
    wire [18:0] encoded_data;
    wire rle_busy;
    wire rle_error;

    // Keep draining the encoder even if the BRAM token capacity is exceeded.
    // In that case the token is discarded and writer_error is raised below.
    assign encoded_ready = (write_state == WR_TOKENS);

    rle_encoder_stream rle_stage (
        .clk(clk),
        .rst(pipeline_rst),
        .valid_in(zigzag_valid),
        .ready_in(zigzag_ready),
        .data_in(zigzag_data),
        .last_in(zigzag_last),
        .valid_out(encoded_valid),
        .ready_out(encoded_ready),
        .data_out(encoded_data),
        .busy(rle_busy),
        .error(rle_error)
    );

    // -----------------------------------------
    // BRAM write-port generation
    // -----------------------------------------

    always @(*) begin
        comp_bram_en = 1'b0;
        comp_bram_we = 4'b0000;
        comp_bram_addr = 17'd0;
        comp_bram_din = 32'd0;

        case (write_state)
            WR_HDR0: begin
                comp_bram_en = 1'b1;
                comp_bram_we = 4'b1111;
                comp_bram_addr = 17'd0;
                comp_bram_din = {HEADER_MAGIC, HEADER_VERSION,
                                 image_q_level};
            end

            WR_HDR1: begin
                comp_bram_en = 1'b1;
                comp_bram_we = 4'b1111;
                comp_bram_addr = 17'd1;
                comp_bram_din = IMAGE_BLOCK_COUNT;
            end

            WR_TOKENS: begin
                if (encoded_valid && encoded_ready &&
                    (token_count < MAX_TOKEN_COUNT)) begin
                    comp_bram_en = 1'b1;
                    comp_bram_we = 4'b1111;
                    comp_bram_addr = token_write_addr;
                    comp_bram_din = {13'd0, encoded_data};
                end
            end

            default: begin
                comp_bram_en = 1'b0;
            end
        endcase
    end

    // -----------------------------------------
    // Image scanner, BRAM writer and completion
    // -----------------------------------------

    always @(posedge clk) begin
        if (rst) begin
            write_state <= WR_IDLE;
            image_active <= 1'b0;
            image_input_done <= 1'b0;
            start_d <= 1'b0;
            image_q_level <= 2'b00;
            token_write_addr <= 17'd2;
            token_count <= 17'd0;
            eob_count <= 11'd0;
            writer_error <= 1'b0;
            pixel_index <= 16'd0;
            done <= 1'b0;
        end
        else begin
            done <= 1'b0;
            start_d <= start;

            if (start_accept) begin
                write_state <= WR_HDR0;
                image_active <= 1'b0;
                image_input_done <= 1'b0;
                image_q_level <= Q_level;
                token_write_addr <= 17'd2;
                token_count <= 17'd0;
                eob_count <= 11'd0;
                writer_error <= 1'b0;
                pixel_index <= 16'd0;
            end
            else begin
                case (write_state)
                    WR_IDLE: begin
                    end

                    // Header word 0 is written on this clock edge.
                    WR_HDR0: begin
                        write_state <= WR_HDR1;
                    end

                    // Header word 1 is written on this clock edge.
                    // Pixels are offered to the DCT starting next cycle.
                    WR_HDR1: begin
                        image_active <= 1'b1;
                        write_state <= WR_TOKENS;
                    end

                    WR_TOKENS: begin
                        if (encoded_valid && encoded_ready) begin
                            // Count only tokens that fit in the allocated BRAM region.
                            if (token_count < MAX_TOKEN_COUNT) begin
                                token_count <= token_count + 17'd1;
                                token_write_addr <= token_write_addr + 17'd1;
                            end
                            else begin
                                writer_error <= 1'b1;
                            end

                            // image_input_done only means the final source pixel was
                            // accepted by the DCT. Several complete blocks can still
                            // be buffered downstream. Finish after the 1024th EOB,
                            // not the first EOB observed after image_input_done.
                            if (encoded_data[18:17] == 2'b10) begin
                                if (eob_count == 11'd1023) begin
                                    eob_count <= 11'd1024;
                                    write_state <= WR_IDLE;
                                    image_input_done <= 1'b0;
                                    done <= 1'b1;
                                end
                                else begin
                                    eob_count <= eob_count + 11'd1;
                                end
                            end
                        end
                    end

                    default: begin
                        write_state <= WR_IDLE;
                        writer_error <= 1'b1;
                    end
                endcase

                if (pixel_fire) begin
                    pixel_index <= pixel_index + 16'd1;
                    if (&pixel_index) begin
                        image_active <= 1'b0;
                        image_input_done <= 1'b1;
                    end
                end
            end
        end
    end

    assign overflow = dct_overflow | zigzag_overflow |
                      rle_error | writer_error;

endmodule
