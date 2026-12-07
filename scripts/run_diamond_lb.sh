#!/bin/bash
# Internal helper: runs scripts/build.tcl with Diamond 3.14 on the build host lb
# (lscc_wslsetup.md Section 4: diamond_env, licence, LD_PRELOAD of the system libstdc++).
# Usage: scripts/run_diamond_lb.sh > logs/diamond_build.log 2>&1
P=$(cd "$(dirname "$0")/.." && pwd)
ssh.exe -T -o BatchMode=yes lb "cd $P/lscc && \
  export LM_LICENSE_FILE=7788@linuxbox.local && \
  export bindir=/mnt/tools/lscc/diamond/3.14/bin/lin64 && \
  source \$bindir/diamond_env && \
  export LD_PRELOAD=/lib/x86_64-linux-gnu/libstdc++.so.6 && \
  \$bindir/pnmainc $P/scripts/build.tcl; echo EXIT=\$?"
