# Timing constraints (all implementations).
# OSCH runs at 26.60 MHz (period 37.594 ns).
create_clock -name osc_clk -period 37.594 [get_pins u_core/u_osch/OSC]

# Asynchronous I/O. SCL and SDA are oversampled and synchronised in I2C2WB_bridge
# (3-tap filter, WISHBONE clock >= 16 x SCL, FPGA-RD-02190); the open-drain SDA
# output changes only while SCL is low, many clocks before the next SCL edge.
# The LEDs are static or a slow heartbeat.
set_false_path -from [get_ports {scl sda}]
set_false_path -to   [get_ports {sda led_n[*]}]
