// tb_dct2d_stream.sv -- dct2d_stream (R1): unsigned pixels in, 12-bit coefficients
// out, Q level carried with each block.  Random input gaps and output stalls.
// Vectors: dct2d_stream/{in,qlev,out,n}.mem
`timescale 1ns/1ps
module tb_dct2d_stream;
`include "tb_common.svh"

localparam MAXB = 4096;
logic [7:0]  vin  [0:64*MAXB-1];
logic [11:0] vout [0:64*MAXB-1];
logic [1:0]  vq   [0:MAXB-1];
integer nblk, nsamp, si = 0, oi = 0;

logic        s_valid = 0, s_last = 0, m_ready = 0;
logic [7:0]  s_data = 0;
logic [1:0]  s_q = 0;
wire         s_ready, m_valid, m_last, busy, done, ovf;
wire signed [11:0] m_data;
wire [1:0]   m_q;

dct2d_stream dut (.clk(clk), .rst(rst),
    .valid_in(s_valid), .ready_in(s_ready), .pixel_in(s_data), .last_in(s_last),
    .Q_level_in(s_q), .valid_out(m_valid), .ready_out(m_ready), .data_out(m_data),
    .last_out(m_last), .Q_level_out(m_q), .busy(busy), .done(done), .overflow(ovf));

// source: holds data until accepted, random idle cycles otherwise
always @(posedge clk) if (!rst) begin
    if (s_valid && s_ready) begin si++; last_progress = cycle; end
    if (!(s_valid && !s_ready)) begin
        if (si < nsamp && src_go()) begin
            s_valid <= 1; s_data <= vin[si]; s_last <= (si % 64 == 63); s_q <= vq[si / 64];
        end else s_valid <= 0;
    end
end

// sink: random backpressure, in-order compare of data, last and Q level
always @(posedge clk) if (!rst) begin
    if (m_valid && m_ready) begin
        if (oi >= nsamp) begin $display("  EXTRA output %0h", m_data); errors++; end
        else begin
            if (m_data !== vout[oi]) mismatch("coef", oi, vout[oi], $unsigned(m_data));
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
    nblk = read_count("dct2d_stream/n.mem"); nsamp = 64 * nblk;
    $readmemh(vpath("dct2d_stream/in.mem"), vin, 0, nsamp - 1);
    $readmemh(vpath("dct2d_stream/out.mem"), vout, 0, nsamp - 1);
    $readmemh(vpath("dct2d_stream/qlev.mem"), vq, 0, nblk - 1);
    $display("tb_dct2d_stream: %0d blocks, gap %0d%%, stall %0d%%", nblk, gap, stall);
    `WAIT_DONE(oi >= nsamp, 5000, "dct2d_stream outputs")
    repeat (200) @(posedge clk);
    if (ovf) begin $display("  overflow flag raised"); errors++; end
    tb_finish("tb_dct2d_stream");
end
endmodule
