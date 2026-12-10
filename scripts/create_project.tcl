# Create the Radiant project lscc/i2c_cfg.rdf with three implementations
# (golden, primary_a, primary_b). Run once; prj_create refuses an existing project
# (delete lscc/ first for a from-scratch rebuild).
set ROOT [file normalize [file join [file dirname [info script]] ..]]
set LSCC [file join $ROOT lscc]

prj_create -name i2c_cfg -dir $LSCC -dev LFMXO4-110HC-5BBG484C -performance 5 \
    -impl golden -impl_dir golden -synthesis synplify
prj_create_impl primary_a -dir primary_a -synthesis synplify
prj_create_impl primary_b -dir primary_b -synthesis synplify

set common [list \
    $ROOT/src/rtl/I2C2WB_bridge.v \
    $ROOT/src/rtl/wb_one_access.sv \
    $ROOT/src/rtl/i2c_cfg_core.sv \
    $ROOT/src/ip/efb_cfg/efb_cfg.ipx \
    $ROOT/src/cst/i2c_cfg.sdc]

foreach impl {golden primary_a primary_b} {
    prj_activate_impl $impl
    foreach f $common { prj_add_source -impl $impl $f }
    prj_add_source -impl $impl $ROOT/src/rtl/i2c_cfg_$impl.sv
    prj_add_source -impl $impl $ROOT/src/cst/$impl.pdc
    prj_set_top_module i2c_cfg_$impl
}
prj_activate_impl primary_a
prj_save
prj_close
