# Run a chain file with the Radiant Programmer (programmerc), printing every result
# (lscc_wslsetup.md Section 3.6). Usage: programmerc run_xcf.tcl <xcf> <FTUSB-n>
set xcf  [lindex $argv 0]
set port [lindex $argv 1]
puts "open: [catch {pgr_project open $xcf} r] $r"
puts "set: [catch {pgr_program set -cable USB2 -portaddress $port} r] $r"
puts "run: [catch {pgr_program run} r] $r"
catch {pgr_project close}
