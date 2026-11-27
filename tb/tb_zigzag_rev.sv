// tb_zigzag_rev.sv -- zigzag_rev_stream (R2): zigzag in, raster out, Q level carried
// Random input gaps and output stalls; in-order compare of every output.
// Vectors: zigzag_rev/{in,qlev,out,n}.mem
`timescale 1ns/1ps
module tb_zigzag_rev;
`include "tb_common.svh"

localparam MAXN = 1 << 18, MAXB = 4096;
logic [12-1:0] vin  [0:MAXN-1];
logic [12-1:0] vout [0:MAXN-1];
logic [1:0]      vq   [0:MAXB-1];
integer nblk, nin, nout, si = 0, oi = 0, sblk = 0;

logic s_valid = 0, s_last = 0, m_ready = 0;
logic [12-1:0] s_data = 0;
logic [1:0] s_q = 0;
wire s_ready, m_valid;
wire [12-1:0] m_data;
wire m_last, busy, ovf;
wire [1:0] m_q;
zigzag_rev_stream dut (.clk(clk), .rst(rst), .valid_in(s_valid), .ready_in(s_ready),
    .data_in(s_data), .last_in(s_last), .Q_level_in(s_q), .valid_out(m_valid),
    .ready_out(m_ready), .data_out(m_data), .last_out(m_last), .Q_level_out(m_q),
    .busy(busy), .overflow(ovf));

always @(posedge clk) if (!rst) begin
    if (s_valid && s_ready) begin
        si++; last_progress = cycle;

    end
    if (!(s_valid && !s_ready)) begin
        if (si < nin && src_go()) begin
            s_valid <= 1; s_data <= vin[si]; s_last <= (si % 64 == 63); s_q <= vq[si / 64];
        end else s_valid <= 0;
    end
end

always @(posedge clk) if (!rst) begin
    if (m_valid && m_ready) begin
        if (oi >= nout) begin $display("  EXTRA output %0h", m_data); errors++; end
        else begin
            if (m_data !== vout[oi]) mismatch("raster", oi, vout[oi], m_data);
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
    nblk = read_count("zigzag_rev/n.mem");
    nin = 64 * nblk; nout = 64 * nblk;
    $readmemh(vpath("zigzag_rev/in.mem"), vin, 0, nin - 1);
    $readmemh(vpath("zigzag_rev/out.mem"), vout, 0, nout - 1);
    $readmemh(vpath("zigzag_rev/qlev.mem"), vq, 0, nblk - 1);
    $display("tb_zigzag_rev: %0d blocks, %0d in, %0d out, gap %0d%%, stall %0d%%", nblk, nin, nout, gap, stall);
    `WAIT_DONE(oi >= nout, 5000, "tb_zigzag_rev outputs")
    repeat (200) @(posedge clk);
    if (ovf) begin $display("  overflow flag raised"); errors++; end
    tb_finish("tb_zigzag_rev");
end
endmodule
