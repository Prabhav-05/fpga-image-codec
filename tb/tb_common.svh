// tb_common.svh -- shared by every R4 testbench (SystemVerilog; Vivado xsim, Verilator 5)
//
// Plusargs:  +VEC=<vectors dir>  (default ../vectors)
//            +GAP=<0..90>        % of cycles the source holds valid low   (default 20)
//            +STALL=<0..90>      % of cycles the sink holds ready low     (default 30)
//            +SEED=<n>           random seed                              (default 1)
// Every testbench ends with exactly one line:
//            TB_RESULT <name> PASS|FAIL errors=<n> checked=<n>

logic clk = 1'b0;
always #5 clk = ~clk;                       // 100 MHz
logic rst = 1'b1;

string  vec;
integer errors = 0, checked = 0;
integer gap = 20, stall = 30, seed = 1;
integer cycle = 0, last_progress = 0;
always @(posedge clk) cycle <= cycle + 1;

function automatic string vpath(string rel);
    return {vec, "/", rel};
endfunction

logic [31:0] count_buf [0:0];              // static: $readmemh target for counts
function automatic integer read_count(string rel);
    $readmemh(vpath(rel), count_buf);
    return count_buf[0];
endfunction

task automatic tb_init();
    if (!$value$plusargs("VEC=%s", vec)) vec = "../vectors";
    void'($value$plusargs("GAP=%d", gap));
    void'($value$plusargs("STALL=%d", stall));
    void'($value$plusargs("SEED=%d", seed));
    void'($urandom(seed));
    rst = 1'b1;
    repeat (5) @(posedge clk);
    rst <= 1'b0;
endtask

// random draws used by sources and sinks
function automatic bit src_go();  return ($urandom % 100) >= gap;   endfunction
function automatic bit sink_go(); return ($urandom % 100) >= stall; endfunction

task automatic mismatch(string what, integer idx, longint exp, longint got);
    errors++;
    if (errors <= 10)
        $display("  MISMATCH %s #%0d (block %0d, pos %0d): expected %0h got %0h",
                 what, idx, idx / 64, idx % 64, exp, got);
endtask

task automatic tb_finish(string name);
    if (errors > 10) $display("  ... %0d mismatches in total", errors);
    $display("TB_RESULT %s %s errors=%0d checked=%0d", name,
             (errors == 0 && checked > 0) ? "PASS" : "FAIL", errors, checked);
    $finish;
endtask

// wait until `cond` is true; fail if nothing is accepted for `idle` cycles
`define WAIT_DONE(cond, idle, what) \
    while (!(cond)) begin \
        @(posedge clk); \
        if (cycle - last_progress > (idle)) begin \
            $display("  TIMEOUT: no progress for %0d cycles waiting for %s", idle, what); \
            errors++; \
            break; \
        end \
    end
