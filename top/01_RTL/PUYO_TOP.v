`timescale 1ns/1ps
//synopsys translate_off
`include "PUYO_SOFT_IP.v"
//synopsys translate_on
//============================================================================
// PUYO_TOP: two engines, each a two-stage pipeline (stage 1: Soft
// IP, stage 2: erase + gravity) with two interleaved slots, with speculative
// chains while the board streams in.
//
// The board arrives row 11 first, row 0 last; R is the lowest fully arrived
// row. A candidate issues as soon as its landing row is known and then stays
// in its slot until it is finished. A round is exact (its mask may be used)
// when no same-colour component that contains a cell moved before the round
// (the placed pair for round 1, the cells that fell in the previous round)
// reaches the rows that have not arrived. The moved cells of a column are its
// colours at or above the lowest row erased in the previous round (em, per
// column, 15 = none); they are always at row R or above. Cells that did not
// move form same-colour clusters of at most 3 cells (the input board has no
// removable group and every earlier round was exact). A component with a
// moved cell that reaches below row R therefore has a last moved cell M on a
// path into the missing rows, followed by at most 2 cells of one cluster
// down to a cell X at row R, and that cluster also holds the cell below X:
// so it has at most 2 cells in the arrived rows. The round is therefore
// exact unless one of these holds (rows R, R+1, R+2):
//   a moved colour at row R; or a moved colour at R+1 with the same colour
//   below; at R+1 with the same colour beside it and the same colour below
//   that; at R+2 with the same colour at R+1 and R below -- where the cell X
//   reached at row R is in a cluster of at most 2 cells that did not move.
// Stage 1 (next to the Soft IP) forms per column the path patterns, "X is in
// a cluster of 3", and "moved colour at row R"; stage 2 combines them. A
// round that is not exact leaves the slot board unchanged and is retried
// two cycles later. (The condition was checked exhaustively: on four pattern
// sets, every accepted round of every candidate gives the true mask.)
// Gravity moves every non-erased cell (empty cells too) down by the number
// of erased cells below it, so the part of the board that has not arrived is
// never touched; every cell is OR-ed into the slot board that enters stage 1
// in its arrival cycle and in the cycle after it, so both slots receive it.
// A candidate ends when a round erases nothing, or erases but no cell falls
// (the next round would erase nothing); the totals of the latter are summed
// by the stage-1 adder in the next cycle and compared one cycle later.
// The next candidate to issue is picked one cycle before it issues and held
// in a register (one-hot); its colours and id are formed from that register
// when it issues. Nothing erases -> the answer is the lowest legal id.
// The engines are the same (engine 2 has its own Soft IP); engine 1 picks
// the lowest candidate that may be picked, engine 2 the highest (the last one
// only when engine 1 waits).
// The best register takes the best of up to four reports per cycle (per
// engine: a candidate that stopped with an empty round, and one that
// finished with an erasing round two cycles earlier). The work after the
// input is shared by four slots, which bounds the latency.
// Inside, a color c (1..4) is stored as {1, c[1:0]} and a cell not yet
// arrived as empty (000); bit 2 alone tells a color.
//============================================================================
module PUYO_TOP(
    input              clk,
    input              rst_n,
    input              in_valid,
    input       [2:0]  in_cell,
    input       [2:0]  in_puyo_a,
    input       [2:0]  in_puyo_b,

    output reg         out_valid,
    output reg  [4:0]  out_best_candidate,
    output reg  [4:0]  out_chain,
    output reg  [6:0]  out_erased
);

// a candidate may be picked during the input once the rows down to
// (landing row - ISSUE_MARGIN) have arrived
localparam ISSUE_MARGIN = 1;

genvar gi, gc, gr, gj, gt, gbk, gd, ge;

//----------------------------------------------------------------------------
// helpers
//----------------------------------------------------------------------------
function [4:0] ENC22;
    input [21:0] oh;
    integer k;
    begin
        ENC22 = 5'd0;
        for (k = 0; k < 22; k = k + 1)
            if (oh[k]) ENC22 = ENC22 | k[4:0];
    end
endfunction

// lowest set bit (one-hot, 0 when none): a Kogge-Stone prefix OR of the
// bits below
function [21:0] LOW22;
    input [21:0] x;
    reg   [21:0] p;
    integer s, k;
    begin
        p = x;
        for (s = 1; s < 22; s = s * 2)
            for (k = 21; k >= s; k = k - 1)
                p[k] = p[k] | p[k-s];
        LOW22 = x & ~{p[20:0], 1'b0};
    end
endfunction

// highest set bit (one-hot, 0 when none): a Kogge-Stone prefix OR of the
// bits above
function [21:0] HIGH22;
    input [21:0] x;
    reg   [21:0] p;
    integer s, k;
    begin
        p = x;
        for (s = 1; s < 22; s = s * 2)
            for (k = 0; k + s <= 21; k = k + 1)
                p[k] = p[k] | p[k+s];
        HIGH22 = x & ~{1'b0, p[21:1]};
    end
endfunction

// one-hot row (12) -> binary row
function [3:0] ENC12;
    input [11:0] oh;
    integer k;
    begin
        ENC12 = 4'd0;
        for (k = 0; k < 12; k = k + 1)
            if (oh[k]) ENC12 = ENC12 | k[3:0];
    end
endfunction

// lowest set row of a column mask as binary, 15 when none
function [3:0] LOWROW;
    input [11:0] v;
    integer k;
    begin
        LOWROW = 4'd15;
        for (k = 11; k >= 0; k = k - 1)
            if (v[k]) LOWROW = k[3:0];
    end
endfunction

// per candidate: all of its columns are set in k (one bit per column)
function [21:0] COLS22;
    input [5:0] k;
    integer c;
    begin
        for (c = 0; c < 6; c = c + 1) begin
            COLS22[c]   = k[c];
            COLS22[6+c] = k[c];
        end
        for (c = 0; c < 5; c = c + 1) begin
            COLS22[12+c] = k[c] & k[c+1];
            COLS22[17+c] = k[c] & k[c+1];
        end
    end
endfunction

// per column {up color, low color} of a one-hot candidate (an AND-OR)
function [35:0] CTL;
    input [21:0] q;
    input [2:0]  a, b;
    integer c;
    reg [2:0] lo, up;
    begin
        for (c = 0; c < 6; c = c + 1) begin
            lo = ({3{q[c]}} & b) | ({3{q[6+c]}} & a);
            up = ({3{q[c]}} & a) | ({3{q[6+c]}} & b);
            if (c <= 4) lo = lo | ({3{q[12+c]}} & a) | ({3{q[17+c]}} & b);
            if (c >= 1) lo = lo | ({3{q[11+c]}} & b) | ({3{q[16+c]}} & a);
            CTL[6*c +: 6] = {up, lo};
        end
    end
endfunction

// lowest legal id: a column with two empty cells gives an id in 0..5, else
// the lowest open column pair gives an id in 12..16 (6..11 and 17..21 are
// legal exactly when 0..5 and 12..16 are)
function [4:0] MINLEG;
    input [21:0] lg;
    integer k;
    begin
        MINLEG = 5'd16;
        for (k = 3; k >= 0; k = k - 1)
            if (lg[12+k]) MINLEG = 5'd12 + k[4:0];
        for (k = 5; k >= 0; k = k - 1)
            if (lg[k]) MINLEG = k[4:0];
    end
endfunction

// at least two bits of v are set (pairwise tree of {any, two})
function AT2;
    input [21:0] v;
    reg [10:0] a1, t1;
    reg [5:0]  a2, t2;
    reg [2:0]  a3, t3;
    reg        a4, t4;
    integer k;
    begin
        for (k = 0; k < 11; k = k + 1) begin
            a1[k] = v[2*k] | v[2*k+1];
            t1[k] = v[2*k] & v[2*k+1];
        end
        for (k = 0; k < 5; k = k + 1) begin
            a2[k] = a1[2*k] | a1[2*k+1];
            t2[k] = t1[2*k] | t1[2*k+1] | (a1[2*k] & a1[2*k+1]);
        end
        a2[5] = a1[10];
        t2[5] = t1[10];
        for (k = 0; k < 3; k = k + 1) begin
            a3[k] = a2[2*k] | a2[2*k+1];
            t3[k] = t2[2*k] | t2[2*k+1] | (a2[2*k] & a2[2*k+1]);
        end
        a4  = a3[0] | a3[1];
        t4  = t3[0] | t3[1] | (a3[0] & a3[1]);
        AT2 = t4 | t3[2] | (a4 & a3[2]);
    end
endfunction

// two cells hold the same colour
function SAME;
    input [2:0] x, y;
    begin
        SAME = x[2] & (x == y);
    end
endfunction

//----------------------------------------------------------------------------
// input
//----------------------------------------------------------------------------
reg  [215:0] brd;
reg  [2:0]   ca, cb;
reg  [6:0]   icnt;                    // input cells seen so far
reg          start;                   // first cycle after the 72nd cell
reg          hold;                    // board frozen until the answer is out
reg          iact;                    // input cycles 1..71
wire         first_in = in_valid & (icnt == 7'd0);
reg          first_d;                 // the cycle after the first input cycle
reg          lastc;                   // input cycle of the 72nd cell
reg          pre;                     // input cycle of the 71st cell
reg          pre2;                    // input cycle of the 70th cell
reg          chk_mode;                // input cycles of cells 2..71
wire         last_in  = lastc;        // in_valid stays high for all 72 cells
always @(posedge clk) begin
    if (first_in) begin
        ca <= {|in_puyo_a, in_puyo_a[1:0]};
        cb <= {|in_puyo_b, in_puyo_b[1:0]};
    end
end
// The board is cleared while idle and in the first input cycle (fill), and
// cell k is written when it arrives. For cells 1..71 the two never meet, so
// all of them load the same value (the input cell, or 000 while clearing)
// and only the load enable is per cell; cell 0 is written in the first input
// cycle itself.
wire    fill = ~hold & ~iact;
wire [2:0] cin  = {|in_cell, in_cell[1:0]};
wire [2:0] wdat = cin & {3{~fill}};
wire [71:0] wen;                      // wen[k]: cell k arrives in this cycle
integer kb;
assign wen[0] = first_in;
generate
for (gi = 1; gi < 72; gi = gi + 1) begin : g_wen
    assign wen[gi] = iact & (icnt == gi);
end
endgenerate
always @(posedge clk) begin
    if (first_in | fill)
        brd[2:0] <= first_in ? cin : 3'b000;
    for (kb = 1; kb < 72; kb = kb + 1)
        if (wen[kb] | fill)
            brd[3*kb +: 3] <= wdat;
end
always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        icnt     <= 7'd0;
        start    <= 1'b0;
        iact     <= 1'b0;
        lastc    <= 1'b0;
        pre      <= 1'b0;
        pre2     <= 1'b0;
        chk_mode <= 1'b0;
        first_d  <= 1'b0;
    end else begin
        icnt     <= in_valid ? icnt + 7'd1 : 7'd0;
        start    <= last_in;
        iact     <= in_valid & (icnt != 7'd71);
        lastc    <= in_valid & (icnt == 7'd70);
        pre      <= in_valid & (icnt == 7'd69);
        pre2     <= in_valid & (icnt == 7'd68);
        chk_mode <= in_valid & (icnt < 7'd70);
        first_d  <= first_in;
    end
end

// the cells that arrive in this and in the previous cycle, as a board: OR-ed
// into the slot board that enters stage 1 (each slot passes there every
// other cycle)
// (in_valid stays high for all 72 cells, so cell k arrived in the previous
// cycle exactly when cell k+1 arrives now; cell 71 arrived in the cycle
// before start)
reg  [2:0]   cin_d;
always @(posedge clk) cin_d <= cin;
wire [215:0] arr;
generate
for (gi = 0; gi < 72; gi = gi + 1) begin : g_arr
    if (gi < 71) begin : g_in
        assign arr[3*gi +: 3] = ({3{wen[gi]}} & cin) | ({3{wen[gi+1]}} & cin_d);
    end else begin : g_last
        assign arr[3*gi +: 3] = ({3{wen[gi]}} & cin) | ({3{start}} & cin_d);
    end
end
endgenerate

// R, the lowest fully arrived row of the board in stage 1 (it holds every
// cell of the cycles before this one): rowR[r] = (R == r), rowR[12] = no row
// yet, rowR[0] = whole board (full); Rb, Rb1, Rb2 = R, R+1, R+2 in binary.
// Advances per six arrivals.
reg  [2:0]   rcnt;
reg  [12:0]  rowR;
reg  [3:0]   Rb, Rb1, Rb2;
always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        rcnt <= 3'd0;
        rowR <= 13'h0001;
        Rb   <= 4'd0;
        Rb1  <= 4'd1;
        Rb2  <= 4'd2;
    end else if (first_in) begin
        rcnt <= 3'd1;
        rowR <= 13'h1000;
        Rb   <= 4'd12;
        Rb1  <= 4'd13;
        Rb2  <= 4'd14;
    end else if (in_valid) begin
        if (rcnt == 3'd5) begin
            rcnt <= 3'd0;
            rowR <= {1'b0, rowR[12:1]};
            Rb   <= Rb  - 4'd1;
            Rb1  <= Rb1 - 4'd1;
            Rb2  <= Rb2 - 4'd1;
        end else begin
            rcnt <= rcnt + 3'd1;
        end
    end
end
wire full = rowR[0];

//----------------------------------------------------------------------------
// static board facts
//----------------------------------------------------------------------------
// nzb: the cell holds a color (bit 2; a cell not yet arrived reads as empty).
// A landing row is an empty cell on top of a color, so it never shows up at
// the edge of the arrived part, except row 0 of a column whose bottom has
// not arrived; row 0 is ignored in input cycles. In the last input cycle the
// last cell (row 0, column 5) is still on the input. It decides the landing
// row of column 5 (rows 0 / 1): the board of an item issued then is formed
// for both values and the input selects at the very end (nz71s). Everything
// else uses the registered board: an item issued in the last input cycle has
// the whole board in its first round, where every round is exact.
wire [71:0] nzb;
wire [71:0] lnd;                      // lnd[12*c+r] : row r is the landing row of column c
wire        nz71s = lastc ? (|in_cell) : brd[215];
generate
for (gi = 0; gi < 72; gi = gi + 1) begin : g_nz
    assign nzb[gi] = brd[3*gi+2];
end
for (gc = 0; gc < 6; gc = gc + 1) begin : g_lnd
    for (gi = 0; gi < 12; gi = gi + 1) begin : g_r
        if (gi == 0) begin : g_r0
            assign lnd[12*gc] = ~nzb[66+gc] & ~chk_mode;
        end else begin : g_rn
            assign lnd[12*gc+gi] = ~nzb[(11-gi)*6+gc] & nzb[(12-gi)*6+gc];
        end
    end
end
endgenerate
// landing rows 0 / 1 of column 5 for the last cell being empty (_e) / a colour (_o)
wire l60_e = ~chk_mode, l60_o = 1'b0;
wire l61_e = 1'b0,      l61_o = ~nzb[65];

wire [21:0] legal;
generate
for (gc = 0; gc < 6; gc = gc + 1) begin : g_lv
    assign legal[gc]   = ~nzb[6+gc];
    assign legal[6+gc] = ~nzb[6+gc];
end
for (gc = 0; gc < 5; gc = gc + 1) begin : g_lh
    assign legal[12+gc] = ~nzb[gc] & ~nzb[gc+1];
    assign legal[17+gc] = ~nzb[gc] & ~nzb[gc+1];
end
endgenerate

reg same;
always @(posedge clk) same <= (ca == cb);
wire [21:0] mirror = same ? 22'b11111_00000_111111_000000 : 22'd0;

reg  [4:0]  ml;                                   // lowest legal id
always @(posedge clk) if (start) ml <= MINLEG(legal);

//----------------------------------------------------------------------------
// scheduler: the next item is picked into a register one cycle before it
// issues
//----------------------------------------------------------------------------
reg  [21:0] isd;                                  // candidates picked during the input
reg  [5:0]  nok_r;
reg  [21:0] pm;                                   // candidates still to pick (after the input)
reg         nv;                                   // engine 1, next item: valid
reg  [21:0] nq;                                   // its candidate (one-hot)
wire [35:0] nctl = CTL(nq, ca, cb);               // its colours per column {up, low}
reg         run;
wire        fin;

wire        req;                                  // no item continues: the engine takes one
// the next item waits: the only input of the scheduler that comes from stage
// 2 late in the cycle; every state update below is formed for "the register
// loads" and selected by nhold at the very end
wire        nhold = nv & ~req;

// input-phase picks (up to two cycles before the last input cycle): the
// lowest candidate whose landing row and the rows below it down to
// (landing row - ISSUE_MARGIN) have arrived: 6*(12-gi+ISSUE_MARGIN) cells
wire        inp = chk_mode & ~pre;
wire [11:0] rok;
generate
for (gi = 0; gi < 12; gi = gi + 1) begin : g_rok
    if (gi >= ISSUE_MARGIN + 1) begin : g_on
        assign rok[gi] = (icnt >= 72 + 6 * ISSUE_MARGIN - 6 * gi);
    end else begin : g_off
        assign rok[gi] = 1'b0;
    end
end
endgenerate
wire [5:0]  nok;
generate
for (gc = 0; gc < 6; gc = gc + 1) begin : g_nok
    assign nok[gc] = |(lnd[12*gc +: 12] & rok);
end
endgenerate
always @(posedge clk) nok_r <= nok;
// engine 2 picks the highest candidate (engine 1 the lowest); it takes the
// last one only when engine 1 waits
reg         nvB;                                  // engine 2, next item: valid
reg  [21:0] nqB;                                  // its candidate (one-hot)
wire        reqB;                                 // no item of engine 2 continues
wire        nholdB = nvB & ~reqB;                 // its next item waits
wire [21:0] rel  = COLS22(nok_r) & legal & ~mirror & ~isd;
wire [21:0] ck1  = LOW22(rel);
wire [21:0] ckB  = HIGH22(rel);
wire        pki  = inp & (|rel);                  // engine 1 picks a candidate during the input
wire        pkiB = pki & (AT2(rel) | nhold);      // engine 2 picks one
always @(posedge clk) begin
    if (first_d) isd <= 22'd0;
    else         isd <= isd | ({22{pki & ~nhold}} & ck1) | ({22{pkiB & ~nholdB}} & ckB);
end

// post-input list, formed two cycles before the last input cycle from the
// live candidates: legal, not a mirror, not picked during the input. From the
// cycle before the last input cycle on, the engines pick from the list. The
// input-phase picks of the cycle that forms the list are not in isd yet;
// they are in the next-item registers in the following cycle, and are taken
// out of the list there.
wire        postm = pre | lastc | start | run;
wire [21:0] alive = legal & ~mirror & ~isd;
wire [21:0] pmP   = pm & ~({22{pre & nv}} & nq) & ~({22{pre & nvB}} & nqB);   // may be picked now
wire [21:0] lowP  = LOW22(pmP);
wire [21:0] highP = HIGH22(pmP);
wire        pkcB  = postm & (|pmP) & (AT2(pmP) | nhold);
wire [21:0] tkB   = {22{~nholdB & pkcB}} & highP;   // taken by engine 2 in this cycle
wire [21:0] pm_next = pre2 ? alive : (nhold ? pmP : (pmP & ~({22{postm}} & lowP))) & ~tkB;

// what would be picked
always @(posedge clk or negedge rst_n) begin
    if (!rst_n)      nv <= 1'b0;
    else if (~nhold) nv <= pki | (postm & (|pmP));
end
always @(posedge clk) if (~nhold) nq <= inp ? ck1 : lowP;
wire [4:0]  nid = ENC22(nq);                      // id of the next item
always @(posedge clk or negedge rst_n) begin
    if (!rst_n)       nvB <= 1'b0;
    else if (~nholdB) nvB <= pkiB | pkcB;
end
always @(posedge clk) if (~nholdB) nqB <= inp ? ckB : highP;
wire [4:0]  nidB  = ENC22(nqB);
wire [35:0] nctlB = CTL(nqB, ca, cb);

// the board of the next item
wire [215:0] placed;
generate
for (gi = 0; gi < 72; gi = gi + 1) begin : g_place
    localparam R = 11 - gi / 6;
    localparam C = gi % 6;
    if (R == 0) begin : g_r0
        assign placed[3*gi +: 3] = brd[3*gi +: 3] | ({3{lnd[12*C]}} & nctl[6*C +: 3]);
    end else begin : g_rn
        assign placed[3*gi +: 3] = brd[3*gi +: 3] | ({3{lnd[12*C+R]}} & nctl[6*C +: 3])
                                                  | ({3{lnd[12*C+R-1]}} & nctl[6*C+3 +: 3]);
    end
end
endgenerate
// cells (5,0) (5,1) (5,2) = 71, 65, 59 for both values of the last cell
wire [2:0] lo5 = nctl[30 +: 3], up5 = nctl[33 +: 3];
wire [8:0] placed_e, placed_o;        // {cell 59, cell 65, cell 71}
assign placed_e[2:0] = brd[213 +: 3] | ({3{l60_e}} & lo5);
assign placed_o[2:0] = brd[213 +: 3] | ({3{l60_o}} & lo5);
assign placed_e[5:3] = brd[195 +: 3] | ({3{l61_e}} & lo5) | ({3{l60_e}} & up5);
assign placed_o[5:3] = brd[195 +: 3] | ({3{l61_o}} & lo5) | ({3{l60_o}} & up5);
assign placed_e[8:6] = brd[177 +: 3] | ({3{lnd[62]}} & lo5) | ({3{l61_e}} & up5);
assign placed_o[8:6] = brd[177 +: 3] | ({3{lnd[62]}} & lo5) | ({3{l61_o}} & up5);

// the same for engine 2's next item
wire [215:0] placedB;
generate
for (gi = 0; gi < 72; gi = gi + 1) begin : g_placeB
    localparam R = 11 - gi / 6;
    localparam C = gi % 6;
    if (R == 0) begin : g_r0
        assign placedB[3*gi +: 3] = brd[3*gi +: 3] | ({3{lnd[12*C]}} & nctlB[6*C +: 3]);
    end else begin : g_rn
        assign placedB[3*gi +: 3] = brd[3*gi +: 3] | ({3{lnd[12*C+R]}} & nctlB[6*C +: 3])
                                                   | ({3{lnd[12*C+R-1]}} & nctlB[6*C+3 +: 3]);
    end
end
endgenerate
wire [2:0] lo5B = nctlB[30 +: 3], up5B = nctlB[33 +: 3];
wire [8:0] placedB_e, placedB_o;      // {cell 59, cell 65, cell 71}
assign placedB_e[2:0] = brd[213 +: 3] | ({3{l60_e}} & lo5B);
assign placedB_o[2:0] = brd[213 +: 3] | ({3{l60_o}} & lo5B);
assign placedB_e[5:3] = brd[195 +: 3] | ({3{l61_e}} & lo5B) | ({3{l60_e}} & up5B);
assign placedB_o[5:3] = brd[195 +: 3] | ({3{l61_o}} & lo5B) | ({3{l60_o}} & up5B);
assign placedB_e[8:6] = brd[177 +: 3] | ({3{lnd[62]}} & lo5B) | ({3{l61_e}} & up5B);
assign placedB_o[8:6] = brd[177 +: 3] | ({3{lnd[62]}} & lo5B) | ({3{l61_o}} & up5B);

// lowest moved row per column of a new item: the landing row of each column
// it uses (a used column has a low colour), none (15) elsewhere
wire [23:0] em_init, em_initB;
generate
for (gc = 0; gc < 6; gc = gc + 1) begin : g_emi
    assign em_init[4*gc +: 4]  = nctl[6*gc+2]  ? ENC12(lnd[12*gc +: 12]) : 4'd15;
    assign em_initB[4*gc +: 4] = nctlB[6*gc+2] ? ENC12(lnd[12*gc +: 12]) : 4'd15;
end
endgenerate

//----------------------------------------------------------------------------
// engine
//----------------------------------------------------------------------------
// stage 1: Soft IP
reg  [215:0] b1;
reg          v1;
reg  [4:0]   id1, ch1;                // candidate id, chain before the last round
reg  [6:0]   er1;                     // erased before the last round
reg  [3:0]   pd0, pd1, pd2, pd3, pd4; // erased count of the last round, five parts of <= 15 cells
reg          n1;                      // item in stage 1 is new: counters count as 0
reg  [23:0]  em1;                     // lowest moved row per column (15 = none)
wire [71:0]  m1;
wire [6:0]   en1;
PUYO_SOFT_IP #(.WIDTH(6), .HEIGHT(12)) u_ip (.board_in(b1), .erase_mask(m1), .erase_num(en1));

// engine 2: the same two stages and slot registers
reg  [215:0] bB1, bB2;
reg  [71:0]  mB2;
reg          vB1, vB2, nB1;
reg  [4:0]   idB1, idB2, chB1, chB2;
reg  [6:0]   erB1, erB2;
reg  [3:0]   pdB0, pdB1, pdB2, pdB3, pdB4;
reg  [23:0]  emB1, emB2;
wire [71:0]  mB1;
wire [6:0]   enB1;
PUYO_SOFT_IP #(.WIDTH(6), .HEIGHT(12)) u_ip2 (.board_in(bB1), .erase_mask(mB1), .erase_num(enB1));

// exactness of the round in stage 1 of each engine (see the header): cells
// of rows R, R+1, R+2 ({engine 2, engine 1})
wire [431:0] xbi = {bB1, b1};
wire [47:0]  xem = {emB1, em1};
wire [11:0]  xmv0, xpth, xbig3;
generate
for (ge = 0; ge < 2; ge = ge + 1) begin : g_x
wire [17:0] xr0, xr1, xr2;            // xr_d[3c+:3] : cell (column c, row R+d)
for (gc = 0; gc < 6; gc = gc + 1) begin : g_xsel
    for (gd = 0; gd < 3; gd = gd + 1) begin : g_d
        wire [35:0] t;
        for (gr = 0; gr < 12; gr = gr + 1) begin : g_r
            if (gr + gd <= 11) begin : g_on
                assign t[3*gr +: 3] = {3{rowR[gr]}} & xbi[216*ge + 3*((11-gr-gd)*6+gc) +: 3];
            end else begin : g_off
                assign t[3*gr +: 3] = 3'd0;
            end
        end
        wire [2:0] sel = t[2:0] | t[5:3] | t[8:6] | t[11:9] | t[14:12] | t[17:15]
                       | t[20:18] | t[23:21] | t[26:24] | t[29:27] | t[32:30] | t[35:33];
        if (gd == 0) begin : g_x0
            assign xr0[3*gc +: 3] = sel;
        end else if (gd == 1) begin : g_x1
            assign xr1[3*gc +: 3] = sel;
        end else begin : g_x2
            assign xr2[3*gc +: 3] = sel;
        end
    end
end
wire [5:0] mv0, mv1, mv2;             // moved colour at row R / R+1 / R+2
wire [4:0] h0, h1;                    // same colour: (R,c)-(R,c+1), (R+1,c)-(R+1,c+1)
wire [5:0] v01, v12;                  // same colour: (R,c)-(R+1,c), (R+1,c)-(R+2,c)
for (gc = 0; gc < 6; gc = gc + 1) begin : g_mv
    wire [3:0] em = xem[24*ge + 4*gc +: 4];
    assign mv0[gc] = xr0[3*gc+2] & (Rb  >= em);
    assign mv1[gc] = xr1[3*gc+2] & (Rb1 >= em);
    assign mv2[gc] = xr2[3*gc+2] & (Rb2 >= em);
    assign v01[gc] = SAME(xr0[3*gc +: 3], xr1[3*gc +: 3]);
    assign v12[gc] = SAME(xr1[3*gc +: 3], xr2[3*gc +: 3]);
    if (gc < 5) begin : g_h
        assign h0[gc] = SAME(xr0[3*gc +: 3], xr0[3*gc+3 +: 3]);
        assign h1[gc] = SAME(xr1[3*gc +: 3], xr1[3*gc+3 +: 3]);
    end
end
// big3[c]: the cell (R,c) is in a cluster of at least 3 cells that did not
// move (such a cluster is complete, it cannot reach the missing rows)
wire [5:0] big3;
for (gc = 0; gc < 6; gc = gc + 1) begin : g_b3
    wire nL = (gc > 0) ? (h0[(gc>0)?gc-1:0] & ~mv0[(gc>0)?gc-1:0]) : 1'b0;
    wire nR = (gc < 5) ? (h0[(gc<5)?gc:0]   & ~mv0[(gc<5)?gc+1:0]) : 1'b0;
    wire nU = v01[gc] & ~mv1[gc];
    wire L2 = (gc > 1) ? (h0[(gc>1)?gc-2:0]  & ~mv0[(gc>1)?gc-2:0]) : 1'b0;
    wire LU = (gc > 0) ? (v01[(gc>0)?gc-1:0] & ~mv1[(gc>0)?gc-1:0]) : 1'b0;
    wire R2 = (gc < 4) ? (h0[(gc<4)?gc+1:0]  & ~mv0[(gc<4)?gc+2:0]) : 1'b0;
    wire RU = (gc < 5) ? (v01[(gc<5)?gc+1:0] & ~mv1[(gc<5)?gc+1:0]) : 1'b0;
    wire U2 = v12[gc] & ~mv2[gc];
    wire UL = (gc > 0) ? (h1[(gc>0)?gc-1:0] & ~mv1[(gc>0)?gc-1:0]) : 1'b0;
    wire UR = (gc < 5) ? (h1[(gc<5)?gc:0]   & ~mv1[(gc<5)?gc+1:0]) : 1'b0;
    assign big3[gc] = (nL & nR) | (nL & nU) | (nR & nU) |
                      (nL & (L2 | LU)) | (nR & (R2 | RU)) | (nU & (U2 | UL | UR));
end
// per column x: a moved cell with a path of 1 or 2 same-colour cells that
// ends at (R,x) (pth: above it; two above it; above the cell beside it, then
// beside), and a moved colour at (R,x) itself (mvr). The round is exact
// unless mvr, or pth at a cell whose cluster has at most 2 cells. The last
// step (with big3) is done in stage 2 from registers.
wire [5:0] pth;
for (gc = 0; gc < 6; gc = gc + 1) begin : g_reach
    wire pcl = (gc > 0) ? (mv1[(gc>0)?gc-1:0] & h1[(gc>0)?gc-1:0] & v01[gc]) : 1'b0;
    wire pcr = (gc < 5) ? (mv1[(gc<5)?gc+1:0] & h1[(gc<5)?gc:0]   & v01[gc]) : 1'b0;
    assign pth[gc] = (mv1[gc] & v01[gc]) | (mv2[gc] & v12[gc] & v01[gc]) | pcl | pcr;
end
assign xmv0[6*ge +: 6]  = mv0;
assign xpth[6*ge +: 6]  = pth;
assign xbig3[6*ge +: 6] = big3;
end
endgenerate

// stage 2: gravity
reg  [215:0] b2;
reg  [71:0]  m2;
reg          v2;
reg  [4:0]   id2, ch2;
reg  [6:0]   er2;
reg  [23:0]  em2;
reg  [5:0]   mvr2, pth2, b32;         // exactness parts from stage 1 (see there)
reg  [5:0]   mvr2B, pth2B, b32B;      // the same for engine 2
reg          full2;
wire         acc2  = full2 | ~((|mvr2)  | (|(pth2  & ~b32)));    // the round in stage 2 is exact
wire         acc2B = full2 | ~((|mvr2B) | (|(pth2B & ~b32B)));

// gravity (both engines: {engine 2, engine 1}): every cell that is not
// erased keeps its order and falls by the number of erased cells below it
// (empty cells are moved like cells, so the part of the board that has not
// arrived yet is never pulled down)
wire [431:0] gvi = {bB2, b2};
wire [143:0] gvm = {mB2, m2};
wire [431:0] gvo;
wire [143:0] gvk;                     // gvk[i]: the cell above cell i is a colour that is not erased
generate
for (ge = 0; ge < 2; ge = ge + 1) begin : g_eng
for (gc = 0; gc < 6; gc = gc + 1) begin : g_col
    wire [35:0] cv;
    wire [11:0] e, kp, nz;
    for (gr = 0; gr < 12; gr = gr + 1) begin : g_cell
        assign cv[3*gr +: 3] = gvi[216*ge + 3*((11-gr)*6+gc) +: 3];
        assign e[gr]  = gvm[72*ge + (11-gr)*6+gc];
        assign nz[gr] = cv[3*gr+2];
        assign kp[gr] = ~e[gr];
        if (gr < 11) begin : g_ka
            assign gvk[72*ge + (11-gr)*6+gc] = nz[gr+1] & ~e[gr+1];
        end else begin : g_ka0
            assign gvk[72*ge + (11-gr)*6+gc] = 1'b0;
        end
    end
    wire [35:0] lo;
    wire [14:0] kh;
    for (gbk = 0; gbk < 3; gbk = gbk + 1) begin : g_blk
        wire k0 = kp[4*gbk], k1 = kp[4*gbk+1], k2 = kp[4*gbk+2], k3 = kp[4*gbk+3];
        wire [2:0] x0 = cv[3*(4*gbk) +: 3];
        wire [2:0] x1 = cv[3*(4*gbk+1) +: 3];
        wire [2:0] x2 = cv[3*(4*gbk+2) +: 3];
        wire [2:0] x3 = cv[3*(4*gbk+3) +: 3];
        wire r1_0 = ~k0,               r1_1 = k0;
        wire r2_0 = ~k0 & ~k1,         r2_1 = k0 ^ k1,        r2_2 = k0 & k1;
        wire r3_0 = ~k0 & ~k1 & ~k2;
        wire r3_1 = (k0 & ~k1 & ~k2) | (~k0 & k1 & ~k2) | (~k0 & ~k1 & k2);
        wire r3_2 = (k0 & k1 & ~k2) | (k0 & ~k1 & k2) | (~k0 & k1 & k2);
        wire r3_3 = k0 & k1 & k2;
        assign lo[12*gbk +: 3]   = ({3{k0}} & x0) | ({3{k1 & r1_0}} & x1) | ({3{k2 & r2_0}} & x2) | ({3{k3 & r3_0}} & x3);
        assign lo[12*gbk+3 +: 3] =                  ({3{k1 & r1_1}} & x1) | ({3{k2 & r2_1}} & x2) | ({3{k3 & r3_1}} & x3);
        assign lo[12*gbk+6 +: 3] =                                          ({3{k2 & r2_2}} & x2) | ({3{k3 & r3_2}} & x3);
        assign lo[12*gbk+9 +: 3] =                                                                  ({3{k3 & r3_3}} & x3);
        assign kh[5*gbk +: 5] = {k3 & r3_3, (k3 & r3_2) | (~k3 & r3_3), (k3 & r3_1) | (~k3 & r3_2),
                                 (k3 & r3_0) | (~k3 & r3_1), ~k3 & r3_0};
    end
    wire [8:0] s01;
    for (gt = 0; gt < 9; gt = gt + 1) begin : g_s01
        wire [4:0] t;
        for (gj = 0; gj < 5; gj = gj + 1) begin : g_t
            if (gt - gj >= 0 && gt - gj <= 4) begin : g_on
                assign t[gj] = kh[gj] & kh[5+gt-gj];
            end else begin : g_off
                assign t[gj] = 1'b0;
            end
        end
        assign s01[gt] = |t;
    end
    for (gj = 0; gj < 12; gj = gj + 1) begin : g_out
        wire [2:0] a0, a1, a2;
        if (gj < 4) begin : g_a0
            assign a0 = lo[3*gj +: 3];
        end else begin : g_a0n
            assign a0 = 3'd0;
        end
        wire [11:0] t1, t2;
        for (gt = 0; gt < 4; gt = gt + 1) begin : g_t
            if (gj - gt >= 0 && gj - gt <= 4) begin : g_on1
                assign t1[3*gt +: 3] = {3{kh[gj-gt]}} & lo[12+3*gt +: 3];
            end else begin : g_off1
                assign t1[3*gt +: 3] = 3'd0;
            end
            if (gj - gt >= 0 && gj - gt <= 8) begin : g_on2
                assign t2[3*gt +: 3] = {3{s01[gj-gt]}} & lo[24+3*gt +: 3];
            end else begin : g_off2
                assign t2[3*gt +: 3] = 3'd0;
            end
        end
        assign a1 = t1[2:0] | t1[5:3] | t1[8:6] | t1[11:9];
        assign a2 = t2[2:0] | t2[5:3] | t2[8:6] | t2[11:9];
        assign gvo[216*ge + 3*((11-gj)*6+gc) +: 3] = a0 | a1 | a2;
    end
end
end
endgenerate
wire [215:0] grv  = gvo[215:0];
wire [71:0]  kpa  = gvk[71:0];
wire [215:0] grvB = gvo[431:216];
wire [71:0]  kpaB = gvk[143:72];

// erased cells of this round in five parts of at most 15 cells: a 4-bit
// count needs one adder level less than a 5-bit one, and the sum in stage 1
// (six operands) is as deep as with five
reg  [3:0] cnt0, cnt1, cnt2, cnt3, cnt4;
integer    kc;
always @(*) begin
    cnt0 = 4'd0; cnt1 = 4'd0; cnt2 = 4'd0; cnt3 = 4'd0; cnt4 = 4'd0;
    for (kc = 0; kc < 15; kc = kc + 1) begin
        cnt0 = cnt0 + m2[kc];
        cnt1 = cnt1 + m2[15+kc];
    end
    for (kc = 0; kc < 14; kc = kc + 1) begin
        cnt2 = cnt2 + m2[30+kc];
        cnt3 = cnt3 + m2[44+kc];
        cnt4 = cnt4 + m2[58+kc];
    end
end
reg  [3:0] cB0, cB1, cB2, cB3, cB4;   // the same for engine 2
integer    kd;
always @(*) begin
    cB0 = 4'd0; cB1 = 4'd0; cB2 = 4'd0; cB3 = 4'd0; cB4 = 4'd0;
    for (kd = 0; kd < 15; kd = kd + 1) begin
        cB0 = cB0 + mB2[kd];
        cB1 = cB1 + mB2[15+kd];
    end
    for (kd = 0; kd < 14; kd = kd + 1) begin
        cB2 = cB2 + mB2[30+kd];
        cB3 = cB3 + mB2[44+kd];
        cB4 = cB4 + mB2[58+kd];
    end
end

// lowest erased row per column (the cells that fall land at or above it:
// the moved cells of the next round)
wire [23:0] em_new, em_newB;
generate
for (gc = 0; gc < 6; gc = gc + 1) begin : g_emn
    wire [11:0] mc, mcB;
    for (gr = 0; gr < 12; gr = gr + 1) begin : g_r
        assign mc[gr]  = m2[(11-gr)*6+gc];
        assign mcB[gr] = mB2[(11-gr)*6+gc];
    end
    assign em_new[4*gc +: 4]  = LOWROW(mc);
    assign em_newB[4*gc +: 4] = LOWROW(mcB);
end
endgenerate

// stage-2 outcome of a candidate round
wire nzm   = |m2;                     // the round erased something
wire fall  = |(m2 & kpa);             // ... and some colour above an erased cell falls
wire s_grv = v2 & acc2 & fall;        // the chain goes on
wire s_b2  = v2 & ~acc2;              // not exact yet: retry
wire cont  = s_grv | s_b2;
wire dz    = v2 & acc2 & ~nzm;        // erased nothing: finished, totals complete
wire dnf   = v2 & acc2 & nzm & ~fall; // erased, nothing fell: finished after this round
wire upd   = acc2 & nzm;              // the round's erase counts
assign req = ~cont;

wire [6:0] s1 = er1 + pd0 + pd1 + pd2 + pd3 + pd4;

always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin v1 <= 1'b0; v2 <= 1'b0; end
    else begin v1 <= nv | cont; v2 <= v1; end    // = (nv & req) | cont
end
// next slot board: the gravity result, the unchanged board (retry) or a new
// item. s_grv (it needs the fall test of this round's mask) comes last, so
// it only drives the final 2:1 choice; the other choice is formed first.
wire [215:0] b1_e = (s_b2 ? b2 : placed) | arr;
wire [215:0] b1_d = s_grv ? (grv | arr) : b1_e;
// the three cells the last input cell decides, for both of its values
wire [8:0] grv5  = {grv[177 +: 3], grv[195 +: 3], grv[213 +: 3]};
wire [8:0] b25   = {b2[177 +: 3], b2[195 +: 3], b2[213 +: 3]};
wire [8:0] arr5  = {arr[177 +: 3], arr[195 +: 3], arr[213 +: 3]};
wire [8:0] b1_e5 = (s_b2 ? b25 : (nz71s ? placed_o : placed_e)) | arr5;
wire [8:0] b1_d5 = s_grv ? (grv5 | arr5) : b1_e5;
always @(posedge clk) begin
    b2 <= b1; m2 <= m1; id2 <= id1; em2 <= em1;
    mvr2 <= xmv0[5:0]; pth2 <= xpth[5:0]; b32 <= xbig3[5:0]; full2 <= full;
    ch2 <= n1 ? 5'd0 : ch1;
    er2 <= n1 ? 7'd0 : s1;
    b1 <= b1_d;
    b1[213 +: 3] <= b1_d5[2:0];
    b1[195 +: 3] <= b1_d5[5:3];
    b1[177 +: 3] <= b1_d5[8:6];
    id1 <= s_grv ? id2 : (s_b2 ? id2 : nid);
    em1 <= s_grv ? em_new : (s_b2 ? em2 : em_init);   // s_grv implies an erase
    n1  <= ~cont;
    ch1 <= ch2 + {4'd0, upd}; er1 <= er2;
    pd0 <= cnt0 & {4{acc2}}; pd1 <= cnt1 & {4{acc2}}; pd2 <= cnt2 & {4{acc2}};
    pd3 <= cnt3 & {4{acc2}}; pd4 <= cnt4 & {4{acc2}};
end

// engine 2: stage-2 outcome and the slot registers (as for engine 1)
wire nzmB   = |mB2;
wire fallB  = |(mB2 & kpaB);
wire s_grvB = vB2 & acc2B & fallB;    // the chain goes on
wire s_b2B  = vB2 & ~acc2B;           // not exact yet: retry
wire contB  = s_grvB | s_b2B;
wire dzB    = vB2 & acc2B & ~nzmB;    // erased nothing: finished, totals complete
wire dnfB   = vB2 & acc2B & nzmB & ~fallB;   // erased, nothing fell: finished after this round
wire updB   = acc2B & nzmB;
assign reqB = ~contB;
wire [6:0] sB1 = erB1 + pdB0 + pdB1 + pdB2 + pdB3 + pdB4;
always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin vB1 <= 1'b0; vB2 <= 1'b0; end
    else begin vB1 <= nvB | contB; vB2 <= vB1; end
end
wire [215:0] bB1_e = (s_b2B ? bB2 : placedB) | arr;
wire [215:0] bB1_d = s_grvB ? (grvB | arr) : bB1_e;
wire [8:0] grvB5  = {grvB[177 +: 3], grvB[195 +: 3], grvB[213 +: 3]};
wire [8:0] bB25   = {bB2[177 +: 3], bB2[195 +: 3], bB2[213 +: 3]};
wire [8:0] bB1_e5 = (s_b2B ? bB25 : (nz71s ? placedB_o : placedB_e)) | arr5;
wire [8:0] bB1_d5 = s_grvB ? (grvB5 | arr5) : bB1_e5;
always @(posedge clk) begin
    bB2 <= bB1; mB2 <= mB1; idB2 <= idB1; emB2 <= emB1;
    mvr2B <= xmv0[11:6]; pth2B <= xpth[11:6]; b32B <= xbig3[11:6];
    chB2 <= nB1 ? 5'd0 : chB1;
    erB2 <= nB1 ? 7'd0 : sB1;
    bB1  <= bB1_d;
    bB1[213 +: 3] <= bB1_d5[2:0];
    bB1[195 +: 3] <= bB1_d5[5:3];
    bB1[177 +: 3] <= bB1_d5[8:6];
    idB1 <= contB ? idB2 : nidB;
    emB1 <= s_grvB ? em_newB : (s_b2B ? emB2 : em_initB);
    nB1  <= ~contB;
    chB1 <= chB2 + {4'd0, updB}; erB1 <= erB2;
    pdB0 <= cB0 & {4{acc2B}}; pdB1 <= cB1 & {4{acc2B}}; pdB2 <= cB2 & {4{acc2B}};
    pdB3 <= cB3 & {4{acc2B}}; pdB4 <= cB4 & {4{acc2B}};
end

// a candidate that finished with an erasing round: its totals are summed by
// the stage-1 adder in the next cycle (z1) and compared the cycle after
reg        z1, rep_v;
reg  [4:0] zid1;
reg  [16:0] rep_key;
always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin z1 <= 1'b0; rep_v <= 1'b0; end
    else begin z1 <= dnf; rep_v <= z1; end
end
always @(posedge clk) begin
    zid1    <= id2;
    rep_key <= {ch1, s1, ~zid1};
end
reg        zB1, repB_v;               // the same for engine 2
reg  [4:0] zidB1;
reg  [16:0] repB_key;
always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin zB1 <= 1'b0; repB_v <= 1'b0; end
    else begin zB1 <= dnfB; repB_v <= zB1; end
end
always @(posedge clk) begin
    zidB1    <= idB2;
    repB_key <= {chB1, sB1, ~zidB1};
end

// an item is in flight: in stage 1, continuing in stage 2, or finishing with
// a report still to be summed (dnf, z1); the report of rep_v is compared in
// the same cycle as fin, so it does not block
wire busy  = v1 | cont | dnf | z1;
wire busyB = vB1 | contB | dnfB | zB1;

//----------------------------------------------------------------------------
// best candidate: a report key is {chain, erased, ~id}, a larger key is a
// better candidate
//----------------------------------------------------------------------------
// (the reports of one cycle are of different candidates: their keys differ)
reg  [4:0]  bi, bc;
reg  [6:0]  be;
wire [16:0] kbst = {bc, be, ~bi};
wire [16:0] krz  = {ch2, er2, ~id2};             // stopped, erased nothing
wire [16:0] krzB = {chB2, erB2, ~idB2};
wire        g0   = rep_v  & (rep_key  > kbst);
wire        g1   = dz     & (krz      > kbst);
wire        g2   = repB_v & (repB_key > kbst);
wire        g3   = dzB    & (krzB     > kbst);
wire        c01  = rep_key > krz,      c02 = rep_key > repB_key, c03 = rep_key > krzB;
wire        c12  = krz > repB_key,     c13 = krz > krzB,         c23 = repB_key > krzB;
wire        t0   = g0 & (~g1 |  c01) & (~g2 |  c02) & (~g3 |  c03);
wire        t1   = g1 & (~g0 | ~c01) & (~g2 |  c12) & (~g3 |  c13);
wire        t2   = g2 & (~g0 | ~c02) & (~g1 | ~c12) & (~g3 |  c23);
wire        t3   = g3 & (~g0 | ~c03) & (~g1 | ~c13) & (~g2 | ~c23);
wire [16:0] knew = ({17{t0}} & rep_key) | ({17{t1}} & krz) | ({17{t2}} & repB_key) | ({17{t3}} & krzB);

//----------------------------------------------------------------------------
// control and outputs
//----------------------------------------------------------------------------
assign fin = (run | start) & ~nv & ~nvB & ~|pm & ~busy & ~busyB;

always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        pm   <= 22'd0;
        run  <= 1'b0;
        hold <= 1'b0;
    end else begin
        pm <= pm_next;
        if (fin)          run <= 1'b0;
        else if (start)   run <= 1'b1;
        if (fin)          hold <= 1'b0;
        else if (last_in) hold <= 1'b1;
    end
end

// cleared in the cycle after the first input cycle: no report arrives in
// the first input cycles (a candidate needs two rows before it is picked)
always @(posedge clk) begin
    if (first_d) begin
        bi <= 5'd31;
        bc <= 5'd0;
        be <= 7'd0;
    end else if (t0 | t1 | t2 | t3) begin
        bi <= ~knew[4:0];
        bc <= knew[16:12];
        be <= knew[11:5];
    end
end

always @(posedge clk or negedge rst_n) begin
    if (!rst_n) out_valid <= 1'b0;
    else        out_valid <= fin;
end
always @(*) begin
    out_best_candidate = out_valid ? ((bc == 5'd0) ? ml : bi) : 5'd0;
    out_chain          = out_valid ? bc : 5'd0;
    out_erased         = out_valid ? be : 7'd0;
end

endmodule
