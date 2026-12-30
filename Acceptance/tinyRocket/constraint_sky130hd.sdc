current_design RocketTile
create_clock -name clock -period 10.0 [get_ports clock]
set_input_delay [expr 10.0 * 0.2] -clock clock [all_inputs -no_clocks]
set_output_delay [expr 10.0 * 0.2] -clock clock [all_outputs]
