// ============================================================================
// codec_ctrl : control FSM, statistics and on-chip checksum verification
//
//   IDLE -> CLEAR -> ENCODE -> CHECK -> DECODE -> DONE        (ERR on fault)
//
//   CLEAR  : latches quality/image, resets the datapath for 4 cycles
//   ENCODE : blk_reader streams the image; ends after NBLK rle_enc blk_done
//   CHECK  : reads the finished compressed stream back from the BRAM and
//            checksums it (robust against rle_enc's ZRL roll-back)
//   DECODE : rle_dec -> ... -> pix_out; ends after W*H pixel writes; the
//            reconstructed-pixel stream is checksummed on the fly
//   DONE   : checksums compared with the reference ROM
//
// Checksum = standard CRC-32 (IEEE 802.3, same as zlib.crc32 / Ethernet):
//   poly 0xEDB88320 (reflected), init 0xFFFFFFFF, final XOR 0xFFFFFFFF
//   cmp : bytes of words 0..nwords-1 of the compressed BRAM, address order,
//         each word least-significant byte first (little endian)
//   rec : pixel bytes in pix_out write order (8x8 block raster order)
//   Python:  zlib.crc32(struct.pack('<%dI' % n, *words) for 32-bit words)   /   zlib.crc32(bytes(px))
//
// Reference ROM (64 x 32 bit), index = {img_sel, q_sel, kind}
//   kind 0 = compressed checksum, 1 = reconstruction checksum, 2 = word count
// ============================================================================
`timescale 1ns/1ps
`include "codec_defs.vh"

module codec_ctrl #(
    parameter W            = 256,
    parameter H            = 256,
    parameter TIMEOUT      = 2_000_000,   // cycles allowed per phase (20 ms)
    parameter AUTO_RESTART = 1,           // re-run when quality/image changes
    parameter REF_EN       = 1,
    parameter CMP_WORD_WIDTH = 16,
    parameter ENCODE_EVENTS = (W / 8) * (H / 8),
    parameter REF_FILE     = "ref_checksums.mem"
)(
    input  wire        clk,
    input  wire        rst,               // synchronous, active high

    // user control (already synchronized/debounced)
    input  wire        start_req,         // 1-cycle pulse
    input  wire [2:0]  q_cfg,
    input  wire        img_cfg,

    // datapath control
    output reg         dp_rst,            // synchronous reset for all datapath modules
    output reg         enc_start,         // 1-cycle pulse -> blk_reader
    output reg         dec_start,         // 1-cycle pulse -> rle_dec
    output reg  [2:0]  q_sel,             // latched for the whole run
    output reg         img_sel,           // latched for the whole run

    // datapath feedback
    input  wire        enc_blk_done,      // rle_enc: one block fully written
    input  wire [16:0] enc_wr_ptr,        // rle_enc: committed word count at blk_done
    input  wire        enc_overflow,      // rle_enc: stream buffer overflow
    input  wire        dec_overflow,
    input  wire        pix_we,            // pix_out: pixel write strobe
    input  wire [7:0]  pix_data,          // pix_out: pixel value written

    // compressed-stream read-back (top muxes this onto BRAM port B)
    output wire        chk_active,
    output wire [16:0] chk_addr,
    input  wire [CMP_WORD_WIDTH-1:0] cmp_rdata,         // BRAM port B data, 1-cycle latency

    // status
    output wire [2:0]  state_o,
    output wire        busy,
    output wire        done,
    output wire        overflow,
    output wire        timeout,
    output wire        cmp_match,
    output wire        rec_match,
    output reg  [31:0] cyc_enc,
    output reg  [31:0] cyc_dec,
    output reg  [16:0] nwords,
    output wire [31:0] cs_cmp,
    output wire [31:0] cs_rec,
    output wire [31:0] ref_cs_cmp,
    output wire [31:0] ref_cs_rec,
    output wire [31:0] ref_nwords
);

    localparam NPIX = W * H;

    localparam [2:0] S_IDLE  = 3'd0,
                     S_CLEAR = 3'd1,
                     S_ENC   = 3'd2,
                     S_CHK   = 3'd3,
                     S_DEC   = 3'd4,
                     S_DONE  = 3'd5,
                     S_ERR   = 3'd6;

    reg [2:0]  state;
    reg        has_run;
    reg [2:0]  clr_cnt;
    reg [19:0] blk_cnt;
    reg [23:0] pix_cnt;
    reg [16:0] chk_cnt;
    reg        chk_v;
    reg [31:0] wd;
    reg        ovf_r, tmo_r;

    // bit-serial CRC-32 unrolled into an XOR network (constant loop bounds)
    function [31:0] crc32_8;
        input [31:0] c;
        input [7:0]  d;
        integer i;
        reg [31:0] x;
        begin
            x = c;
            for (i = 0; i < 8; i = i + 1)
                x = (x[0] ^ d[i]) ? ((x >> 1) ^ 32'hEDB88320) : (x >> 1);
            crc32_8 = x;
        end
    endfunction

    function [31:0] crc32_word;         // little-endian, least significant bit first
        input [31:0] c;
        input [CMP_WORD_WIDTH-1:0] d;
        integer i;
        reg [31:0] x;
        begin
            x = c;
            for (i = 0; i < CMP_WORD_WIDTH; i = i + 1)
                x = (x[0] ^ d[i]) ? ((x >> 1) ^ 32'hEDB88320) : (x >> 1);
            crc32_word = x;
        end
    endfunction

    reg [31:0] crc_cmp, crc_rec;        // raw registers (init all ones)
    assign cs_cmp = ~crc_cmp;
    assign cs_rec = ~crc_rec;

    // ------------------------------------------------------------------
    // start / restart decision
    // ------------------------------------------------------------------
    wire idle_like   = (state == S_IDLE) || (state == S_DONE) || (state == S_ERR);
    wire cfg_changed = has_run && ((q_cfg != q_sel) || (img_cfg != img_sel));
    wire go          = (start_req && idle_like) || ((AUTO_RESTART != 0) && cfg_changed);

    // read-back issue logic
    wire chk_issue = (chk_cnt < {1'b0, nwords}) ;

    assign chk_active = (state == S_CHK);
    assign chk_addr   = chk_cnt;

    // ------------------------------------------------------------------
    // FSM
    // ------------------------------------------------------------------
    always @(posedge clk) begin
        enc_start <= 1'b0;
        dec_start <= 1'b0;

        if (rst) begin
            state   <= S_IDLE;
            dp_rst  <= 1'b1;
            q_sel   <= 3'd0;
            img_sel <= 1'b0;
            has_run <= 1'b0;
            clr_cnt <= 3'd0;
            blk_cnt <= 20'd0;
            pix_cnt <= 24'd0;
            chk_cnt <= 17'd0;
            chk_v   <= 1'b0;
            wd      <= 32'd0;
            ovf_r   <= 1'b0;
            tmo_r   <= 1'b0;
            cyc_enc <= 32'd0;
            cyc_dec <= 32'd0;
            nwords  <= 17'd0;
            crc_cmp <= 32'hFFFFFFFF;
            crc_rec <= 32'hFFFFFFFF;
        end else if (go) begin
            q_sel   <= q_cfg;
            img_sel <= img_cfg;
            has_run <= 1'b1;
            state   <= S_CLEAR;
            dp_rst  <= 1'b1;
            clr_cnt <= 3'd0;
            blk_cnt <= 20'd0;
            pix_cnt <= 24'd0;
            chk_cnt <= 17'd0;
            chk_v   <= 1'b0;
            wd      <= 32'd0;
            ovf_r   <= 1'b0;
            tmo_r   <= 1'b0;
            cyc_enc <= 32'd0;
            cyc_dec <= 32'd0;
            nwords  <= 17'd0;
            crc_cmp <= 32'hFFFFFFFF;
            crc_rec <= 32'hFFFFFFFF;
        end else begin
            case (state)
            S_IDLE: begin
                dp_rst <= 1'b0;
            end

            S_CLEAR: begin
                clr_cnt <= clr_cnt + 3'd1;
                if (clr_cnt == 3'd3) dp_rst <= 1'b0;
                if (clr_cnt == 3'd5) begin
                    enc_start <= 1'b1;
                    state     <= S_ENC;
                end
            end

            S_ENC: begin
                cyc_enc <= cyc_enc + 32'd1;
                wd      <= wd + 32'd1;
                if (enc_overflow) begin
                    ovf_r <= 1'b1;
                    state <= S_ERR;
                end else if (wd >= TIMEOUT) begin
                    tmo_r <= 1'b1;
                    state <= S_ERR;
                end else if (enc_blk_done) begin
                    nwords  <= enc_wr_ptr;
                    blk_cnt <= blk_cnt + 20'd1;
                    if (blk_cnt == ENCODE_EVENTS - 1) begin
                        state   <= S_CHK;
                        wd      <= 32'd0;
                        chk_cnt <= 17'd0;
                        chk_v   <= 1'b0;
                    end
                end
            end

            S_CHK: begin
                wd    <= wd + 32'd1;
                chk_v <= chk_issue;
                if (chk_issue) chk_cnt <= chk_cnt + 17'd1;
                if (chk_v)     crc_cmp <= crc32_word(crc_cmp, cmp_rdata);
                if (!chk_issue && !chk_v) begin
                    state     <= S_DEC;
                    dec_start <= 1'b1;
                    wd        <= 32'd0;
                end
            end

            S_DEC: begin
                cyc_dec <= cyc_dec + 32'd1;
                wd      <= wd + 32'd1;
                if (dec_overflow) begin
                    ovf_r <= 1'b1;
                    state <= S_ERR;
                end else if (wd >= TIMEOUT) begin
                    tmo_r <= 1'b1;
                    state <= S_ERR;
                end else if (pix_we) begin
                    pix_cnt <= pix_cnt + 24'd1;
                    crc_rec <= crc32_8(crc_rec, pix_data);
                    if (pix_cnt == NPIX - 1) state <= S_DONE;
                end
            end

            S_DONE, S_ERR: begin
                // hold results until the next start
            end

            default: state <= S_IDLE;
            endcase
        end
    end

    // ------------------------------------------------------------------
    // reference ROM
    // ------------------------------------------------------------------
    reg [31:0] ref_mem [0:63];
    integer ri;
    initial begin
        for (ri = 0; ri < 64; ri = ri + 1) ref_mem[ri] = 32'd0;
        if (REF_EN != 0) $readmemh(REF_FILE, ref_mem);
    end

    assign ref_cs_cmp = ref_mem[{img_sel, q_sel, 2'd0}];
    assign ref_cs_rec = ref_mem[{img_sel, q_sel, 2'd1}];
    assign ref_nwords = ref_mem[{img_sel, q_sel, 2'd2}];

    wire ref_valid = (ref_nwords != 32'd0);

    // ------------------------------------------------------------------
    // status outputs
    // ------------------------------------------------------------------
    assign state_o  = state;
    assign busy     = (state == S_CLEAR) || (state == S_ENC) ||
                      (state == S_CHK)   || (state == S_DEC);
    assign done     = (state == S_DONE);
    assign overflow = ovf_r;
    assign timeout  = tmo_r;
    assign cmp_match = done && ref_valid && (cs_cmp == ref_cs_cmp) &&
                       ({15'd0, nwords} == ref_nwords);
    assign rec_match = done && ref_valid && (cs_rec == ref_cs_rec);

endmodule
