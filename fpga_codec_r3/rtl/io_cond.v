// ============================================================================
// sync_debounce : 2-FF synchronizer + per-bit debounce (output changes only
// after the input has been stable for CYCLES clocks). For buttons/switches.
// ============================================================================
`timescale 1ns/1ps

module sync_debounce #(
    parameter WIDTH  = 1,
    parameter CYCLES = 1_000_000          // 10 ms at 100 MHz (max 2^24-1)
)(
    input  wire             clk,
    input  wire [WIDTH-1:0] din,
    output wire [WIDTH-1:0] dout
);
    genvar i;
    generate
        for (i = 0; i < WIDTH; i = i + 1) begin : g_bit
            reg        s1 = 1'b0, s2 = 1'b0, q = 1'b0;
            reg [23:0] cnt = 24'd0;
            always @(posedge clk) begin
                s1 <= din[i];
                s2 <= s1;
                if (s2 == q) begin
                    cnt <= 24'd0;
                end else if (cnt >= CYCLES - 1) begin
                    q   <= s2;
                    cnt <= 24'd0;
                end else begin
                    cnt <= cnt + 24'd1;
                end
            end
            assign dout[i] = q;
        end
    endgenerate
endmodule
