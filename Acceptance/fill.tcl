# Inserts filler cells between the placed cells and writes DEF.
foreach f [split $::env(LEFS)] { read_lef /lef/$f }
read_def $::env(DEF)
filler_placement $::env(FILL)
check_placement -verbose
write_def /out/filled.def
exit
