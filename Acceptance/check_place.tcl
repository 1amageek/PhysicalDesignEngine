# Checks the placement of one DEF with the reference tool, which exits with 1 for an illegal one.
# LEFS holds the LEF files of the process, and /in/placed.def is the exported placement.
foreach view $::env(LEFS) { read_lef $view }
read_def /in/placed.def
check_placement -verbose
puts "checked [llength [[ord::get_db_block] getInsts]] instances"
