# Build all three implementations of lscc/i2c_cfg.rdf (synthesis to bitstream).
set ROOT [file normalize [file join [file dirname [info script]] ..]]
prj_open $ROOT/lscc/i2c_cfg.rdf
foreach impl {golden primary_a primary_b} {
    prj_activate_impl $impl
    prj_run_synthesis
    prj_run_map
    prj_run_par
    prj_run_bitstream
}
prj_activate_impl primary_a
prj_save
prj_close
