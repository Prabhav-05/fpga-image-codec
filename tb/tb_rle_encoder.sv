// tb_rle_encoder.sv -- rle_encoder_stream (R2): zigzag coefficients in, 19-bit tokens out
// Random input gaps and output stalls; in-order compare of every output.
// Vectors: rle_encoder/{in,out,n,n_out}.mem
`timescale 1ns/1ps
module tb_rle_encoder;
`include "tb_common.svh"

localparam MAXN = 1 << 18, MAXB = 4096;
logic [12-1:0] vin  [0:MAXN-1];
logic [19-1:0] vout [0:MAXN-1];
logic [1:0]      vq   [0:MAXB-1];
integer nblk, nin, nout, si = 0, oi = 0, sblk = 0;

logic s_valid = 0, s_last = 0, m_ready = 0;
logic [12-1:0] s_data = 0;
logic [1:0] s_q = 0;
wire s_ready, m_valid;
wire [19-1:0] m_data;
wire busy, err;
rle_encoder_stream dut (.clk(clk), .rst(rst), .valid_in(s_valid), .ready_in(s_ready),
    .data_in(s_data), .last_in(s_last), .valid_out(m_valid), .ready_out(m_ready),
    .data_out(m_data), .busy(busy), .error(err));

always @(posedge clk) if (!rst) begin
    if (s_valid && s_ready) begin
        si++; last_progress = cycle;

    end
    if (!(s_valid && !s_ready)) begin
        if (si < nin && src_go()) begin
            s_valid <= 1; s_data <= vin[si]; s_last <= (si % 64 == 63); s_q <= 0;
        end else s_valid <= 0;
    end
end

always @(posedge clk) if (!rst) begin
    if (m_valid && m_ready) begin
        if (oi >= nout) begin $display("  EXTRA output %0h", m_data); errors++; end
        else begin
            if (m_data !== vout[oi]) mismatch("token", oi, vout[oi], m_data);

            checked++;
        end
        oi++; last_progress = cycle;
    end
    m_ready <= sink_go();
end

initial begin
    tb_init();
    nblk = read_count("rle_encoder/n.mem");
    nin = 64 * nblk; nout = read_count("rle_encoder/n_out.mem");
    $readmemh(vpath("rle_encoder/in.mem"), vin, 0, nin - 1);
    $readmemh(vpath("rle_encoder/out.mem"), vout, 0, nout - 1);

    $display("tb_rle_encoder: %0d blocks, %0d in, %0d out, gap %0d%%, stall %0d%%", nblk, nin, nout, gap, stall);
    `WAIT_DONE(oi >= nout, 5000, "tb_rle_encoder outputs")
    repeat (200) @(posedge clk);
    if (err) begin $display("  error flag raised"); errors++; end
    tb_finish("tb_rle_encoder");
end
endmodule
