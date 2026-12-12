`timescale 1ns/1ps
`ifndef PUYO_SOFT_IP_V
`define PUYO_SOFT_IP_V
module PUYO_SOFT_IP #(
    parameter WIDTH  = 6,
    parameter HEIGHT = 12
)(
    input      [WIDTH*HEIGHT*3-1:0]                 board_in,
    output     [WIDTH*HEIGHT-1:0]                   erase_mask,
    output     [$clog2(WIDTH*HEIGHT+1)-1:0]         erase_num
);
//============================================================================
// One elimination round, purely combinational, any WIDTH x HEIGHT board.
// Cell i (row-major, cell 0 = top-left) is erased iff its 4-connected
// same-color component has at least 4 cells. Local rule, no labelling:
//   s(x,y)   : neighbours x and y hold the same non-zero color
//   o(x,y)   : x has a same-color neighbour other than y
//   d3(x)    : x has at least 3 same-color neighbours
//   h(x,y)   = s(x,y) & o(x,y) & o(y,x)   (both ends have degree >= 2)
//   core(x)  = d3(x) | OR_y h(x,y)
//   erase(x) = core(x) | OR_y (s(x,y) & core(y))
// In a component of 4 or more cells every cell of degree >= 2 is a core
// cell (degree 3: itself and three neighbours; degree 2: one of its two
// neighbours has another neighbour, else the component has 3 cells), and a
// cell of degree 1 hangs on a neighbour of degree >= 2, i.e. on a core cell.
// In a component of at most 3 cells no cell is a core cell. Since o() is an
// OR of the other edges of a cell, h() needs no degree count, which keeps
// the path from the edges to the mask short.
//============================================================================
localparam N  = WIDTH * HEIGHT;
localparam CW = $clog2(WIDTH*HEIGHT+1);

wire [N-1:0] eh;     // eh[i] : cell i and its right neighbour i+1
wire [N-1:0] ev;     // ev[i] : cell i and the cell below it, i+WIDTH
wire [N-1:0] ou;     // o(i, upper neighbour)
wire [N-1:0] od;     // o(i, lower neighbour)
wire [N-1:0] ol;     // o(i, left neighbour)
wire [N-1:0] orr;    // o(i, right neighbour)
wire [N-1:0] d3;     // deg >= 3
wire [N-1:0] hh;     // hh[i] : h() of the edge eh[i]
wire [N-1:0] hv;     // hv[i] : h() of the edge ev[i]
wire [N-1:0] core;   // deg >= 2 inside a component of 4 or more cells

genvar i;
generate
// same-color edges
for (i = 0; i < N; i = i + 1) begin : g_edge
    wire [2:0] c = board_in[3*i +: 3];
    if ((i % WIDTH) != WIDTH - 1) begin : g_h
        assign eh[i] = (|c) & (c == board_in[3*(i+1) +: 3]);
    end else begin : g_h0
        assign eh[i] = 1'b0;
    end
    if (i + WIDTH < N) begin : g_v
        assign ev[i] = (|c) & (c == board_in[3*(i+WIDTH) +: 3]);
    end else begin : g_v0
        assign ev[i] = 1'b0;
    end
end

// other-neighbour flags and degree >= 3
for (i = 0; i < N; i = i + 1) begin : g_deg
    wire su, sd, sl, sr;
    if (i >= WIDTH) begin : g_u
        assign su = ev[i-WIDTH];
    end else begin : g_u0
        assign su = 1'b0;
    end
    if ((i % WIDTH) != 0) begin : g_l
        assign sl = eh[i-1];
    end else begin : g_l0
        assign sl = 1'b0;
    end
    assign sd = ev[i];
    assign sr = eh[i];
    wire p = su & sd;
    wire q = sl & sr;
    wire a = su | sd;
    wire b = sl | sr;
    assign ou[i]  = sd | b;
    assign od[i]  = su | b;
    assign ol[i]  = a | sr;
    assign orr[i] = a | sl;
    assign d3[i]  = (p & b) | (q & a);
end

// edges whose two ends both have degree >= 2
for (i = 0; i < N; i = i + 1) begin : g_h
    if ((i % WIDTH) != WIDTH - 1) begin : g_hh
        assign hh[i] = eh[i] & orr[i] & ol[i+1];
    end else begin : g_hh0
        assign hh[i] = 1'b0;
    end
    if (i + WIDTH < N) begin : g_hv
        assign hv[i] = ev[i] & od[i] & ou[i+WIDTH];
    end else begin : g_hv0
        assign hv[i] = 1'b0;
    end
end

// core cells
for (i = 0; i < N; i = i + 1) begin : g_core
    wire tu, tl;
    if (i >= WIDTH) begin : g_u
        assign tu = hv[i-WIDTH];
    end else begin : g_u0
        assign tu = 1'b0;
    end
    if ((i % WIDTH) != 0) begin : g_l
        assign tl = hh[i-1];
    end else begin : g_l0
        assign tl = 1'b0;
    end
    assign core[i] = d3[i] | tu | hv[i] | tl | hh[i];
end

// erase = core cell, or same-color neighbour of a core cell
for (i = 0; i < N; i = i + 1) begin : g_mask
    wire cu, cd, cl, cr;
    if (i >= WIDTH) begin : g_u
        assign cu = ev[i-WIDTH] & core[i-WIDTH];
    end else begin : g_u0
        assign cu = 1'b0;
    end
    if (i + WIDTH < N) begin : g_d
        assign cd = ev[i] & core[i+WIDTH];
    end else begin : g_d0
        assign cd = 1'b0;
    end
    if ((i % WIDTH) != 0) begin : g_l
        assign cl = eh[i-1] & core[i-1];
    end else begin : g_l0
        assign cl = 1'b0;
    end
    if ((i % WIDTH) != WIDTH - 1) begin : g_r
        assign cr = eh[i] & core[i+1];
    end else begin : g_r0
        assign cr = 1'b0;
    end
    assign erase_mask[i] = core[i] | cu | cd | cl | cr;
end
endgenerate

// number of erased cells
reg [CW-1:0] cnt;
integer k;
always @(*) begin
    cnt = {CW{1'b0}};
    for (k = 0; k < N; k = k + 1)
        cnt = cnt + erase_mask[k];
end
assign erase_num = cnt;

endmodule
`endif
