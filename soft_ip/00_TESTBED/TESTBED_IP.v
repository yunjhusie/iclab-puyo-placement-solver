`timescale 1ns/1ps

// PATTERN
`include "../00_TESTBED/PATTERN_IP.v"

// DESIGN
`include "PUYO_SOFT_IP.v"

module TESTBED();
`ifdef IP_WIDTH
    parameter IP_WIDTH = `IP_WIDTH;
`else
    parameter IP_WIDTH = 8;
`endif

`ifdef IP_HEIGHT
    parameter IP_HEIGHT = `IP_HEIGHT;
`else
    parameter IP_HEIGHT = 12;
`endif

localparam CELL_NUM = IP_WIDTH * IP_HEIGHT;

wire [CELL_NUM*3-1:0] board_in;
wire [CELL_NUM-1:0]   erase_mask;
wire [$clog2(CELL_NUM+1)-1:0] erase_num;

initial begin
    $fsdbDumpfile("PUYO_SOFT_IP.fsdb");
    $fsdbDumpvars(0, "+mda");
end
PUYO_SOFT_IP #(
    .WIDTH  (IP_WIDTH),
    .HEIGHT (IP_HEIGHT)
) IP_puyo (
    .board_in   (board_in),
    .erase_mask (erase_mask),
    .erase_num  (erase_num)
);

PATTERN_IP #(
    .WIDTH  (IP_WIDTH),
    .HEIGHT (IP_HEIGHT)
) I_PATTERN (
    .board_in   (board_in),
    .erase_mask (erase_mask),
    .erase_num  (erase_num)
);

endmodule
