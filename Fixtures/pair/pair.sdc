current_design pair
create_clock -name virtual -period 2
set_input_delay 0 -clock virtual [get_ports in]
set_output_delay 0 -clock virtual [get_ports out]
