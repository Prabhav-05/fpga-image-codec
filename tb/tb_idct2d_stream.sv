// tb_idct2d_stream.sv -- idct2d_stream (R1): 20-bit coefficients in, 8-bit pixels out
// Random input gaps and output stalls; in-order compare of every output.
// Vectors: idct2d_stream/{in,out,n}.mem
`timescale 1ns/1ps
module tb_idct2d_stream;
`include "tb_common.svh"

localparam MAXN = 1 << 18, MAXB = 4096;
logic [20-1:0] vin  [0:MAXN-1];
logic [8-1:0] vout [0:MAXN-1];
logic [1:0]      vq   [0:MAXB-1];
integer nblk, nin, nout, si = 0, oi = 0, sblk = 0;

logic s_valid = 0, s_last = 0, m_ready = 0;
logic [20-1:0] s_data = 0;
logic [1:0] s_q = 0;
wire s_ready, m_valid;
wire [8-1:0] m_data;
wire m_last, busy, done, ovf;
idct2d_stream dut (.clk(clk), .rst(rst), .valid_in(s_valid), .ready_in(s_ready),
    .data_in(s_data), .last_in(s_last), .valid_out(m_valid), .ready_out(m_ready),
    .data_out(m_data), .last_out(m_last), .busy(busy), .done(done), .overflow(ovf));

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
            if (m_data !== vout[oi]) mismatch("pixel", oi, vout[oi], m_data);
            if (m_last !== (oi % 64 == 63)) mismatch("last", oi, oi % 64 == 63, m_last);
            checked++;
        end
        oi++; last_progress = cycle;
    end
    m_ready <= sink_go();
end

initial begin
    tb_init();
    nblk = read_count("idct2d_stream/n.mem");
    nin = 64 * nblk; nout = 64 * nblk;
    $readmemh(vpath("idct2d_stream/in.mem"), vin, 0, nin - 1);
    $readmemh(vpath("idct2d_stream/out.mem"), vout, 0, nout - 1);

    $display("tb_idct2d_stream: %0d blocks, %0d in, %0d out, gap %0d%%, stall %0d%%", nblk, nin, nout, gap, stall);
    `WAIT_DONE(oi >= nout, 5000, "tb_idct2d_stream outputs")
    repeat (200) @(posedge clk);
    if (ovf) begin $display("  overflow flag raised"); errors++; end
    tb_finish("tb_idct2d_stream");
end
endmodule
