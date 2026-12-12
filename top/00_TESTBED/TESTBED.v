`timescale 1ns/1ps

// PATTERN
`include "../00_TESTBED/PATTERN.v"
// DESIGN
`ifdef RTL
    `include "PUYO_SOFT_IP.v"
    `include "PUYO_TOP.v"
`elsif GATE
    `include "PUYO_TOP_SYN.v"
`endif

module TESTBED();
    wire        clk;
    wire        rst_n;
    wire        in_valid;
    wire [2:0]  in_cell;
    wire [2:0]  in_puyo_a;
    wire [2:0]  in_puyo_b;

    wire        out_valid;
    wire [4:0]  out_best_candidate;
    wire [4:0]  out_chain;
    wire [6:0]  out_erased;
    initial begin
        `ifdef RTL
            $fsdbDumpfile("PUYO_TOP.fsdb");
            $fsdbDumpvars(0, "+mda");
        `elsif GATE
            $fsdbDumpfile("PUYO_TOP_SYN.fsdb");
            $fsdbDumpvars(0, "+mda");
            $sdf_annotate("PUYO_TOP_SYN.sdf", I_PUYO_TOP);
        `endif
    end

    PUYO_TOP I_PUYO_TOP (
        .clk                (clk),
        .rst_n              (rst_n),
        .in_valid           (in_valid),
        .in_cell            (in_cell),
        .in_puyo_a          (in_puyo_a),
        .in_puyo_b          (in_puyo_b),
        .out_valid          (out_valid),
        .out_best_candidate (out_best_candidate),
        .out_chain          (out_chain),
        .out_erased         (out_erased)
    );
    PATTERN I_PATTERN (
        .clk                (clk),
        .rst_n              (rst_n),
        .in_valid           (in_valid),
        .in_cell            (in_cell),
        .in_puyo_a          (in_puyo_a),
        .in_puyo_b          (in_puyo_b),
        .out_valid          (out_valid),
        .out_best_candidate (out_best_candidate),
        .out_chain          (out_chain),
        .out_erased         (out_erased)
    );

endmodule
