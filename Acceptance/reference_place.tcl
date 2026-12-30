# Places the power grid that PhysicalDesignEngine exported, with the settings of the placement
# stage of the flow scripts. The steps of that stage that change cells are left out:
# remove_buffers, buffer_ports and resize. Overflow 0 makes the timing-driven mode take back
# every change of cells that it tries.
foreach f [split $::env(LIBERTY)] { read_liberty /liberty/$f }
foreach f [split $::env(LEFS)] { read_lef /lef/$f }
read_def /in/grid.def
read_sdc /in/mapped.sdc
source /OpenROAD-flow-scripts/flow/platforms/$::env(PLATFORM)/setRC.tcl

proc cells {} {
  set list {}
  foreach i [[ord::get_db_block] getInsts] { lappend list "[$i getName] [[$i getMaster] getName]" }
  return [lsort $list]
}
set before [cells]
if { $::env(DENSITY_ADDON) ne "" } {
  set bound [gpl::get_global_placement_uniform_density -pad_left 0 -pad_right 0]
  set density [expr { $bound + (1.0 - $bound) * $::env(DENSITY_ADDON) + 0.01 }]
} else {
  set density $::env(DENSITY)
}
puts "REFERENCE density $density seed $::env(SEED)"
global_placement -density $density -pad_left 0 -pad_right 0 -routability_driven -timing_driven \
  -keep_resize_below_overflow 0 -random_seed $::env(SEED) -force_center_initial_place -min_phi_coef 0.95 -max_phi_coef 1.05
detailed_placement
improve_placement -max_displacement {5 1}
optimize_mirroring
check_placement -verbose
if { [cells] ne $before } { error "The placer changed the cells." }
write_def /out/placed.def
exit
