# Diamond 3.14 build of all implementations of lscc/i2c_cfg.ldf.
# Run with pnmainc from any directory:  pnmainc scripts/build.tcl
# Each implementation produces a JEDEC file (internal configuration flash and Feature Row) and a
# bitstream (external SPI flash; used for the golden image).
set root [file normalize [file join [file dirname [info script]] ..]]
prj_project open $root/lscc/i2c_cfg.ldf
foreach impl {primary_a primary_b golden} {
    prj_impl active $impl
    prj_run Synthesis -impl $impl -forceOne
    prj_run Translate -impl $impl
    prj_run Map       -impl $impl
    prj_run Map       -impl $impl -task MapTrace
    prj_run PAR       -impl $impl
    prj_run PAR       -impl $impl -task PARTrace
    prj_run Export    -impl $impl -task Bitgen
    prj_run Export    -impl $impl -task Jedecgen
}
prj_impl active primary_a
prj_project save
prj_project close
