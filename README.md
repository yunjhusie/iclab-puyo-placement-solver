# Puyo Puyo Placement Solver

A design project from the Integrated Circuit Design Laboratory (ICLAB) at National
Yang Ming Chiao Tung University, Fall 2026 (October 2026).

Ranked 15th of 118 students, with a course score of 96.4 out of 100. The design runs
at a 3.3 ns clock.

## Problem

Puyo Puyo is a falling-tile puzzle. The board is 6 columns by 12 rows, and each
cell is empty or holds one of four colors. A group of four or more cells of the same
color that touch horizontally or vertically is erased. The cells above then fall,
which can form new groups. Each round that erases something adds one to the chain
count.

The task is a solver that, given the board and the next pair of pieces A and B,
finds the best place to drop the pair. There are 22 candidate placements:

| Candidate ID | Orientation | Position |
|---|---|---|
| 0 to 5 | A above B | Column = ID |
| 6 to 11 | B above A | Column = ID - 6 |
| 12 to 16 | A left of B | Left column = ID - 12 |
| 17 to 21 | B left of A | Left column = ID - 17 |

The pieces fall by gravity, and in a horizontal placement each piece falls in its
own column. A vertical candidate is illegal when its column has fewer than two empty
cells, and a horizontal one when either column is full. For every legal candidate,
the solver must run the whole chain reaction. The best candidate has the most
chains, then the most erased cells in total (the placed pieces included), then the
lowest ID.

The project has two modules.

- `PUYO_SOFT_IP` is purely combinational and parameterized by WIDTH and HEIGHT. For
  one board state it outputs a mask of the cells to erase in this round and their
  count. It must be written with `generate` and without lookup tables. Its test runs
  six board sizes: 3 x 4, 4 x 6, 5 x 8, 6 x 10, 6 x 12, and 8 x 12.
- `PUYO_TOP` receives the board and the pair and outputs the best candidate. It must
  use `PUYO_SOFT_IP` for elimination, and it does the erasing, gravity, chain
  counting, and comparison itself.

| Signal | Direction | Width | Meaning |
|---|---|---|---|
| `clk`, `rst_n` | Input | 1 each | Clock and asynchronous active-low reset |
| `in_valid` | Input | 1 | High for 72 cycles while the board streams in |
| `in_cell` | Input | 3 | One cell: 0 empty, 1 to 4 a color. Row 11 (top) first, row 0 last, left to right in each row |
| `in_puyo_a`, `in_puyo_b` | Input | 3 each | Colors of A and B, valid on the first input cycle |
| `out_valid` | Output | 1 | High for one cycle with the answer |
| `out_best_candidate` | Output | 5 | Best candidate ID, 0 to 21 |
| `out_chain` | Output | 5 | Chain count of the best candidate |
| `out_erased` | Output | 7 | Total erased cells of the best candidate |

The answer must come within 200 cycles after the input ends. The cell area must not
exceed 1,000,000 um^2, the clock period must be at most 20 ns in steps of 0.1 ns,
and the synthesized design must have no latches. The top module's function in RTL
and gate-level simulation is 50% of the grade, the Soft IP's function is 20%, and
performance is 30%. Performance is area times clock period times latency.

## Approach

The Soft IP decides each cell from its neighbors only, without labeling connected
components. The top module starts candidates while the board is still arriving and
runs four of them at a time on two copies of the Soft IP. The Soft IP passed all six
board sizes, and the top module passed RTL simulation, synthesis, and gate-level
simulation on the first attempt.

## Soft IP: One Elimination Round

`PUYO_SOFT_IP` does not label connected components, which would need a long chain of
logic. It decides each cell from local signals that look only at a cell's
neighbors:

- s(x, y): neighbors x and y hold the same non-empty color.
- o(x, y): x has a same-color neighbor other than y.
- d3(x): x has at least three same-color neighbors.
- h(x, y) = s(x, y) & o(x, y) & o(y, x): an edge whose two ends both have degree 2 or
  more.
- core(x) = d3(x) | OR over y of h(x, y).
- erase(x) = core(x) | OR over y of (s(x, y) & core(y)).

This is exact. In a group of four or more cells, every cell of degree 2 or more is a
core cell, and every cell of degree 1 hangs on a core cell. In a group of three or
fewer, no cell is a core cell. Because o() is an OR over a cell's other edges, h()
needs no degree count, which keeps the path from the inputs to the mask short.

## Top Module: Chains While the Board Streams In

`PUYO_TOP` evaluates candidates while the board is still arriving instead of waiting
for all 72 cells.

- Two engines. Each engine is a two-stage pipeline: stage 1 is a Soft IP, and stage
  2 erases cells and applies gravity. Each engine has two interleaved slots, so four
  candidates are in flight. Engine 1 picks the lowest candidate it may start, and
  engine 2 the highest.
- Early start. The board arrives from row 11 down to row 0. A candidate starts as
  soon as its landing row is known, which is after the rows down to one below that
  row have arrived.
- Exact rounds on a partial board. A round can only be trusted if no same-color
  group that contains a moved cell can reach the rows that have not arrived yet.
  The design checks this condition from rows R, R+1, and R+2, where R is the lowest
  fully arrived row. A round that is not exact leaves the board unchanged and
  retries two cycles later. The condition was checked exhaustively: on four pattern
  sets, every accepted round of every candidate gave the true mask.
- Gravity without touching missing rows. Every cell moves down by the number of
  erased cells below it, so the part of the board that has not arrived is never
  touched. Each arriving cell is merged into the slot boards in its arrival cycle
  and the next one, so both slots receive it.
- Early stop. A candidate ends when a round erases nothing, or when it erases but no
  cell falls, since the next round would then erase nothing.
- Choosing the answer. Each result is ranked by the key {chain, erased, ~id}: more
  chains first, then more erased cells, then the lower candidate id. If nothing
  erases, the answer is the lowest legal id. The best register takes up to four
  results per cycle.
- Fast priority logic. The lowest and highest candidate picks use Kogge-Stone
  prefix ORs. The scheduler picks the next candidate one cycle before it issues, as
  a one-hot register.

## Choosing the Clock Period

A synthesis sweep over clock periods from 2.9 ns to 3.5 ns gave:

| Clock (ns) | Worst slack (ns) | Area | Area x clock |
|---|---|---|---|
| 3.5 | 0.00 | 374,610 | 1,311,136 |
| 3.4 | 0.00 | 383,760 | 1,304,783 |
| 3.3 | 0.00 | 393,287 | 1,297,848 |
| 3.2 | 0.00 | 411,314 | 1,316,206 |
| 3.1 | 0.00 | 442,675 | 1,372,292 |
| 3.0 | -0.03 | 480,472 | 1,441,417 |
| 2.9 | -0.08 | 484,316 | 1,404,516 |

Timing closes down to 3.1 ns, and the product of area and clock period is smallest
at 3.3 ns. That is the clock period that was submitted. The sweep used a variant of
the synthesis script that adds `set_max_area 0` and a second, incremental
`compile_ultra`. The submitted script in `top/02_SYN` is the plain version, and the
grading results below come from that script.

## Results

These are the course's grading results for the submitted design.

| Item | Result |
|---|---|
| Clock period | 3.3 ns |
| Cell area | 396,393 um^2 (limit 1,000,000) |
| Latency in the grading run | 7,653 cycles in total |
| Performance (area x clock x latency) | 1.001 x 10^10 |
| Soft IP | Passed all six board sizes |
| Rank | 15th of 118 students |
| Course score | 96.4 / 100 |
| RTL simulation, synthesis, gate-level simulation | Passed on the first attempt |

## Files

The project has two flows that follow the course layout. `top` is the full design,
with folders for the testbench, RTL simulation, synthesis, and gate-level
simulation. `soft_ip` tests the Soft IP alone at other board sizes.

| Path | Contents | Author |
|---|---|---|
| `top/01_RTL/PUYO_TOP.v` | The top module with the two engines, the exactness check, the scheduler, and the best-candidate register | Me |
| `top/01_RTL/PUYO_SOFT_IP.v`, `soft_ip/01_RTL/PUYO_SOFT_IP.v` | The parameterized Soft IP for one elimination round. The same file in both flows | Me |
| `top/02_SYN/syn.tcl` | Design Compiler script as submitted. The specification asks each student to write their own. It reads both files with analyze and elaborate, sets the 3.3 ns clock, the half-period input and output delays, and the 0.05 output load, and runs `compile_ultra -no_autoungroup` so the Soft IP stays a separate block in the netlist | Me |
| `top/00_TESTBED/TESTBED.v` | Testbench top for `PUYO_TOP`. It includes the RTL or the synthesized netlist depending on the `RTL` and `GATE` macros | Course |
| `soft_ip/00_TESTBED/TESTBED_IP.v` | Testbench top for the Soft IP. The board size comes from the `IP_WIDTH` and `IP_HEIGHT` macros, 8 x 12 by default | Course |
| `soft_ip/01_RTL/PUYO_SOFT_IP_demo.v` | Wrapper that instantiates the Soft IP with a given width and height | Course |
| `*/00_TESTBED/filelist.f`, `*/00_TESTBED/makefile` | File lists naming the testbench of each flow, and makefiles for VCS, Xcelium, Design Compiler, and Verdi | Course |
| `*/01_RTL/01_run_vcs_rtl`, `02_irun_rtl`, `03_xrun_rtl`, `04_verdi`, `05_nWave` | RTL simulation with VCS, irun, or xrun, and the Verdi and nWave waveform viewers | Course |
| `top/02_SYN/01_run_dc_shell`, `02_run_design_vision`, `03_read_dv_rtl`, `04_read_ddc` | Synthesis, and Design Vision on its own, on the RTL, or on the synthesized design | Course |
| `top/03_GATE/01_run_vcs_gate`, `02_irun_gate`, `03_xrun_gate`, `04_verdi`, `05_nWave` | Gate-level simulation with VCS, irun, or xrun, and the Verdi and nWave waveform viewers | Course |
| `*/08_check`, `*/09_clean_up` | Checks of each step (pass or fail, latency, latches, timing, area), and cleanup | Course |
| `spec/puyo_placement_solver_spec.pdf` | The course specification, with its password removed | Course |

## Usage

The specification gives the reference commands. In `top/01_RTL`, `./01_run_vcs_rtl`
runs RTL simulation. In `top/02_SYN`, `./01_run_dc_shell` runs synthesis and writes
the timing and area reports to `top/02_SYN/Report`. In `top/03_GATE`,
`./01_run_vcs_gate` runs gate-level simulation. In `soft_ip/01_RTL`,
`./01_run_vcs_rtl` tests the Soft IP.

The course workstation linked the files of each `00_TESTBED` folder into its run
folders, and a setup file pointed Design Compiler at the cell library. Neither is
part of this repository. The makefiles read tool and library locations from the
`VERDI_HOME`, `SYNOPSYS`, and `UMC018_CBDK` environment variables, which replace the
paths of the course workstation.

A run also needs the standard cell library and the test patterns,
`top/00_TESTBED/PATTERN.v` and `soft_ip/00_TESTBED/PATTERN_IP.v`, with their input
and answer files. Neither is included. The course's pattern templates declare the
ports and have empty bodies.

## Notes

The standard cell library is not included because it is licensed to the course.
Simulation and synthesis outputs are not included either. The file names had the
course account removed, one comment in `PUYO_TOP.v` was shortened, and the
workstation paths in the makefiles were changed. The design is otherwise as
submitted.
