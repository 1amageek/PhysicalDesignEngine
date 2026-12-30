# Prepares a mapped netlist for placers that may not change it.
# The mapper adds many small buffers without knowledge of positions. They are removed,
# and buffers are added only where a net exceeds a limit of the library.
source $::env(SCRIPTS_DIR)/load.tcl
load_design 1_synth.odb
foreach p [list $::env(TIEHI_CELL_AND_PORT) $::env(TIELO_CELL_AND_PORT)] {
  repair_tie_fanout -separation 0 [lindex $p 0]/[lindex $p 1]
}
remove_buffers
repair_design -pre_placement
write_verilog /work/mapped.v
write_sdc -no_timestamp /work/mapped.sdc
set block [ord::get_db_block]
foreach key {macros sequential buffers pins} { set count($key) 0 }
foreach instance [$block getInsts] {
  set master [$instance getMaster]
  if {[$master isBlock]} { incr count(macros) }
  if {[$master isSequential]} { incr count(sequential) }
  if {[string match *buf_* [$master getName]]} { incr count(buffers) }
}
foreach net [$block getNets] { incr count(pins) [expr {[$net getITermCount] + [$net getBTermCount]}] }
puts "COUNTS cells=[llength [$block getInsts]] nets=[llength [$block getNets]] ports=[llength [$block getBTerms]] pins=$count(pins) macros=$count(macros) sequential=$count(sequential) buffers=$count(buffers)"
exit
