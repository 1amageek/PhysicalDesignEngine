# Reads the grid that PhysicalDesignEngine exported, checks it, places the cells, and writes DEF.
foreach f [split $::env(LEFS)] { read_lef /lef/$f }
read_def /in/grid.def
foreach n {VDD VSS} { if {[catch {check_power_grid -net $n -error_file /out/$n.rpt} e]} { puts "GRID $n FAILED $e" } else { puts "GRID $n ok" } }
global_placement -density $::env(DENSITY) -skip_io
detailed_placement
check_placement -verbose
foreach n {VDD VSS} { if {[catch {check_power_grid -net $n -error_file /out/$n-placed.rpt} e]} { puts "PLACED GRID $n FAILED $e" } else { puts "PLACED GRID $n ok" } }
write_def /out/placed.def
exit
