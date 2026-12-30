# Routes a design that detailed placement finished, then reports antenna ratios of every net.
foreach f [split $::env(LEFS)] { read_lef /lef/$f }
read_def /in/placed.def
set_routing_layers -signal $::env(LAYERS)
global_route -guide_file /out/route.guide
detailed_route -output_drc /out/drc.rpt -or_seed 1 -or_k 0 -droute_end_iter 64 -verbose 0
check_antennas -verbose -report_file /out/antenna.rpt
write_def /out/routed.def
exit
