#!/bin/bash
# Generates the EFB core src/ip/config_efb/config_EFB.v on the build host with Diamond 3.14 scuba
# (same command line as the FPGA-RD-02190 IPexpress run, with -freq set to the OSCH frequency).
# Internal helper: runs on lb over ssh.exe. Usage: scripts/gen_efb.sh
P=$(cd "$(dirname "$0")/.." && pwd)
mkdir -p "$P/src/ip/config_efb"
ssh.exe -T -o BatchMode=yes lb "cd $P/src/ip/config_efb && \
  export bindir=/mnt/tools/lscc/diamond/3.14/bin/lin64 && \
  source \$bindir/diamond_env && \
  /mnt/tools/lscc/diamond/3.14/ispfpga/bin/lin64/scuba -w -n config_EFB -lang verilog -synth synplify \
    -bus_exp 7 -bb -type efb -arch xo3c00f -freq 26.6 -wb -dev 9400; echo EXIT=\$?"
