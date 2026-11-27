// tb_rle_decoder.sv -- rle_decoder_stream (R2): 19-bit tokens in, zigzag coefficients out, Q level carried
// Random input gaps and output stalls; in-order compare of every output.
// Vectors: rle_decoder/{in,qlev,out,n,n_in}.mem
`timescale 1ns/1ps
module tb_rle_decoder;
`include "tb_common.svh"

localparam MAXN = 1 << 18, MAXB = 4096;
logic [19-1:0] vin  [0:MAXN-1];
logic [12-1:0] vout [0:MAXN-1];
logic [1:0]      vq   [0:MAXB-1];
integer nblk, nin, nout, si = 0, oi = 0, sblk = 0;

logic s_valid = 0, s_last = 0, m_ready = 0;
logic [19-1:0] s_data = 0;
logic [1:0] s_q = 0;
wire s_ready, m_valid;
wire [12-1:0] m_data;
wire m_last, busy, err;
wire [1:0] m_q;
rle_decoder_stream dut (.clk(clk), .rst(rst), .valid_in(s_valid), .ready_in(s_ready),
    .token_in(s_data), .Q_level_in(s_q), .valid_out(m_valid), .ready_out(m_ready),
    .data_out(m_data), .last_out(m_last), .Q_level_out(m_q), .busy(busy), .error(err));

always @(posedge clk) if (!rst) begin
    if (s_valid && s_ready) begin
        si++; last_progress = cycle;
        if (s_data[18:17] == 2'b10) sblk++;   // EOB ends the block
    end
    if (!(s_valid && !s_ready)) begin
        if (si < nin && src_go()) begin
            s_valid <= 1; s_data <= vin[si]; s_last <= 1'b0; s_q <= vq[sblk];
        end else s_valid <= 0;
    end
end

always @(posedge clk) if (!rst) begin
    if (m_valid && m_ready) begin
        if (oi >= nout) begin $display("  EXTRA output %0h", m_data); errors++; end
        else begin
            if (m_data !== vout[oi]) mismatch("coef", oi, vout[oi], m_data);
            if (m_last !== (oi % 64 == 63)) mismatch("last", oi, oi % 64 == 63, m_last);
            if (m_q !== vq[oi / 64]) mismatch("Q_level_out", oi, vq[oi / 64], m_q);
            checked++;
        end
        oi++; last_progress = cycle;
    end
    m_ready <= sink_go();
end

initial begin
    tb_init();
    nblk = read_count("rle_decoder/n.mem");
    nin = read_count("rle_decoder/n_in.mem"); nout = 64 * nblk;
    $readmemh(vpath("rle_decoder/in.mem"), vin, 0, nin - 1);
    $readmemh(vpath("rle_decoder/out.mem"), vout, 0, nout - 1);
    $readmemh(vpath("rle_decoder/qlev.mem"), vq, 0, nblk - 1);
    $display("tb_rle_decoder: %0d blocks, %0d in, %0d out, gap %0d%%, stall %0d%%", nblk, nin, nout, gap, stall);
    `WAIT_DONE(oi >= nout, 5000, "tb_rle_decoder outputs")
    repeat (200) @(posedge clk);
    if (err) begin $display("  error flag raised"); errors++; end
    tb_finish("tb_rle_decoder");
end
endmodule
