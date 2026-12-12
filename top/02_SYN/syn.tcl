#======================================================
#
# Synopsys Synthesis Scripts (Design Vision dctcl mode)
#
#======================================================


#======================================================
#  Global Parameters
#======================================================
set DESIGN "PUYO_TOP"
# keep the same value as `CYCLE_TIME for GATE in 00_TESTBED/PATTERN.v
set CYCLE 3.3
set INPUT_DLY [expr 0.5*$CYCLE]
set OUTPUT_DLY [expr 0.5*$CYCLE]
set RTL_DIR "../01_RTL"

#======================================================
#  Read RTL Code
#======================================================
set hdlin_auto_save_templates TRUE
analyze -f verilog [list $RTL_DIR/PUYO_SOFT_IP.v $RTL_DIR/$DESIGN.v]
elaborate $DESIGN
current_design $DESIGN
link

#======================================================
#  Global Setting
#======================================================
set_wire_load_mode top

#======================================================
#  Set Design Constraints
#======================================================
create_clock -name clk -period $CYCLE [get_ports clk]
set_dont_touch_network             [get_clocks clk]
set_fix_hold                       [get_clocks clk]

set_input_delay   $INPUT_DLY  -clock clk   [all_inputs]
set_output_delay  $OUTPUT_DLY -clock clk   [all_outputs]
set_input_delay 0 -clock clk clk
set_input_delay 0 -clock clk rst_n

set_load 0.05 [all_outputs]

report_clock -skew clk
check_timing

#======================================================
#  Optimization
#======================================================
file mkdir Report
file mkdir Netlist
check_design > Report/$DESIGN\.check
set_fix_multiple_port_nets -all -buffer_constants [get_designs *]
# keep the PUYO_SOFT_IP hierarchy in the netlist (spec #5: TA will check the hierarchy)
compile_ultra -no_autoungroup

#======================================================
#  Output Reports
#======================================================
report_design  >  Report/$DESIGN\.design
report_resource >  Report/$DESIGN\.resource
report_timing -max_paths 20 >  Report/$DESIGN\.timing
report_area -hierarchy >  Report/$DESIGN\.area
report_power > Report/$DESIGN\.power
report_clock > Report/$DESIGN\.clock
report_port >  Report/$DESIGN\.port

#======================================================
#  Change Naming Rule
#======================================================
set bus_inference_style "%s\[%d\]"
set bus_naming_style "%s\[%d\]"
set hdlout_internal_busses true
change_names -hierarchy -rule verilog
define_name_rules name_rule -allowed "a-z A-Z 0-9 _" -max_length 255 -type cell
define_name_rules name_rule -allowed "a-z A-Z 0-9 _[]" -max_length 255 -type net
define_name_rules name_rule -map {{"\\*cell\\*" "cell"}}
define_name_rules name_rule -case_insensitive
change_names -hierarchy -rules name_rule

#======================================================
#  Output Results
#======================================================
set verilogout_higher_designs_first true
write -format verilog -output Netlist/$DESIGN\_SYN.v -hierarchy
write -format ddc     -hierarchy -output $DESIGN\_SYN.ddc
write_sdf -version 3.0 -context verilog -load_delay cell Netlist/$DESIGN\_SYN.sdf -significant_digits 6
write_sdc Netlist/$DESIGN\_SYN.sdc

#======================================================
#  Finish and Quit
#======================================================
report_area
report_timing
exit