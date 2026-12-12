//++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++
// File Name   : PUYO_SOFT_IP_demo.v
// Module Name : PUYO_SOFT_IP_demo
// Description : Parameterized wrapper for the Soft IP
//++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++

`include "PUYO_SOFT_IP.v"

module PUYO_SOFT_IP_demo #(
    parameter WIDTH  = 6,
    parameter HEIGHT = 12
)(
    input  [WIDTH*HEIGHT*3-1:0] board_in,
    output [WIDTH*HEIGHT-1:0]   erase_mask,
    output [$clog2(WIDTH*HEIGHT+1)-1:0] erase_num
);

PUYO_SOFT_IP #(
    .WIDTH  (WIDTH),
    .HEIGHT (HEIGHT)
) I_PUYO_SOFT_IP (
    .board_in   (board_in),
    .erase_mask (erase_mask),
    .erase_num  (erase_num)
);

endmodule
