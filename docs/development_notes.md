# Development notes: I2C_Config (MachXO4)

> This document records how the design was developed and tested and may contain references to
> the internal development environment (the build host `lb`, `/mnt/lscc` and `/mnt/tools`
> paths, the `lattice-prompt` MCP server, board serial numbers). These are not needed to use or
> rebuild the design.

Requirement, decisions and test plan: [design_plan.md](design_plan.md). Branch `machxo4`; the
project was restarted on the MachXO4 Development Board on 2026-12-10 as a new project.

## 1. Sources and changes

- `src/rtl/I2C2WB_bridge.v`: FPGA-RD-02190 v1.0, unchanged except the four simulation-only
  `#100` delays removed.
- `src/rtl/i2c_cfg_core.sv`: OSCH (`NOM_FREQ "26.60"`), power-on reset, bridge, `efb_cfg`, LEDs.
- `src/ip/efb_cfg`: generated 2026-12-10 with `radiant_ip_generate`:
  - `vlnv=latticesemi.com:module:lscc_efb:1.3.0`, `name=efb_cfg`,
    `output_dir=/mnt/lscc/devel/Claude/I2C_Config/src/ip/efb_cfg`,
    `device=LFMXO4-110HC-5BBG484C`;
  - `cfg_values`: `EFB_WB_IN:True; EFB_INTERFACE_IN:WISHBONE; EFB_WB_CLK_FREQ_TB:26.6;
    EFB_I2C1_IN:False; EFB_I2C2_IN:False; EFB_SPI_IN:False; EFB_TC_IN:False; EFB_PLL_IN:False;
    EFB_UFM_IN:False`.
  - The generated wrapper keeps `EFB_UFM_BOOT("INT_SINGLE_BOOT_CFG0")`. The boot sequence is
    set by the sysCONFIG options, and bitgen reports `DUALBOOTGOLDEN EXTERNAL`; the actual boot
    behaviour is checked in T5 and T7.
- `src/tb/cfg_wb_model.sv`: behavioural EFB configuration model (module `efb_cfg`), IDCODE
  0x712BE043, command set and status bits checked against FPGA-TN-02393 Tables 8.2 and 8.3
  (erase CFG = operand bit 18, `0E 04 00 00`).

## 2. Build B1 (Radiant 2026.1.1, 2026-12-10)

- Project created with `radiant_build_detached(tcl_path=.../scripts/create_project.tcl)`. The
  tool reports `failed` because no build stage runs; the `.rdf` was created with the three
  implementations ([`logs/create_project.log`](../logs/create_project.log)).
- `radiant_build_detached(rdf_path=..., impl=golden)` ignored `impl` and rebuilt the active
  implementation (`primary_a`). All three are therefore built with
  `radiant_build_detached(tcl_path=.../scripts/build.tcl)`, which activates each one
  ([`logs/build_all.log`](../logs/build_all.log), 54 s).
- Results, identical for all three implementations:
  - `PAR_SUMMARY` timing score setup 0.000, hold 0.000; `validate_timing` valid, constraint
    coverage 100 %, no failing endpoints at any corner;
  - 109 registers, 128 LUT4, EFB 1/1, oscillator 1/1, 19 PIO sites;
  - Synplify estimate for `osc_clk` (26.6 MHz requested) 161.8 MHz.
- The first build had 96.5 % coverage: SCL/SDA inputs, the SDA output and the LEDs. They are
  asynchronous by design (the bridge oversamples SCL/SDA through a 3-tap filter), so
  [`src/cst/i2c_cfg.sdc`](../src/cst/i2c_cfg.sdc) declares them false paths.
- Bitgen preference table (all images): `JTAG_PORT ENABLE`, `SDM_PORT DISABLE`,
  `MASTER_SPI_PORT ENABLE`, `I2C_PORT DISABLE`, `CONFIGURATION CFG`, `SLAVE_SPI_PORT DISABLE`,
  `DUALBOOTGOLDEN EXTERNAL`, `MCCLK_FREQ 2.08`.
- Pad report: `scl` B12 (PT27C, LVCMOS33_IN, PULLMODE UP), `sda` A12 (PT27D, LVCMOS33_BIDI,
  PULLMODE UP), LEDs G1 H2 J2 F4 H1 J1 G3 G4.
- JEDEC: 2224 configuration pages, Feature Row `0000000000000000`, FEABITS `0000010001110000`
  (0x0470), USERCODE as set in each `.pdc`.
- `validate_topology`: accepts only Lattice IP nodes. Run with the single IP node
  (`lscc_efb` 1.3.0, family LFMXO4): valid. The bridge (custom RTL) and OSCH (primitive) are
  outside its scope.
- Reviewed warnings:
  - bitgen 71363781 / map 61261042: "When using the Master SPI interface for configuration, it
    is recommended that the PROGRAMN, DONE and INITN pins be used". See design plan O6.
  - Synplify pruning of `wb_adr` bits: the bridge only uses addresses 0x70, 0x71 and 0x73.
  - EFB wrapper: unused tamper/APB wires removed; unused EFB I2C/SPI I/O instances ignored.
  - MT246 "Blackbox EFB is missing a user supplied timing model".
  - I2C2WB_bridge.v line 278: 9-bit expression truncated to 8 (FPGA-RD-02190 code, unchanged).

## 3. Simulation

### S1: RTL simulation with the behavioural EFB model (2026-12-10)

`simulate_rtl_detached(work_dir=.../sim, sim_dir=.../sim/rtl, device=lfmxo4,
sim_filelist=.../sim/rtl_filelist.f, top=tb_i2c_cfg, skip_validate=true, clean=true)`:
`TEST PASSED`, 0 errors, 0 warnings ([`logs/sim_rtl.log`](../logs/sim_rtl.log)). At 100 and
400 kHz: IDCODE 0x712BE043, address 0x41 ignored, USERCODE, erase, 4-page program, single-page
read-back, DONE, USERCODE after update `PRMB`; 94 frames.

### S2: EFB WISHBONE cycle length with the Lattice EFB model (design plan O4, 2026-12-10)

`simulate_rtl_detached(work_dir=.../sim, sim_dir=.../sim/efb_ack, device=lfmxo4,
sim_filelist=.../sim/efb_ack_filelist.f, top=tb_efb_ack, skip_validate=true, clean=true)`:
`TEST PASSED` ([`logs/sim_efb_ack.log`](../logs/sim_efb_ack.log)).

- [`src/tb/tb_efb_ack.sv`](../src/tb/tb_efb_ack.sv) drives the generated `efb_cfg` (Lattice
  `lfmxo4` EFB model) first with standard WISHBONE (wait for ack), then with the bridge's timing
  (STB for two clocks, data sampled on the second edge, ack ignored).
- Result: all 10 accesses (writes to 0x70 and 0x71, reads of 0x73) acknowledged after 2 clocks;
  both timings read the same ID. The bridge's assumption holds; no `ack` wait is needed.
- The model needs `PUR_INST.PURNET` at the testbench top; `lfmxo4` has no PUR model, so the
  testbench has a stub (`tb_pur_stub`).
- **Known tool issue, design check for future software releases (O7):** the MachXO4 EFB
  simulation model may not return the correct device ID; it was ported incorrectly from the
  MachXO3 EFB model (user, 2026-12-10). Radiant 2026.1.1 returns 0x012B2043, not 0x712BE043.
  A fix is scheduled for a release not yet known. Re-run S2 with each new Radiant release; once
  the model returns 0x712BE043, make `tb_efb_ack` require it.

## 4. Host tool

[`scripts/xo4_cfg_i2c.py`](../scripts/xo4_cfg_i2c.py), retargeted 2026-12-10: IDCODE 0x712BE043,
FPGA-TN-02393 command references, URL from `$XO4_I2C_URL`. `--dry-run program` with
`lscc/primary_a/i2c_cfg_primary_a.jed` parses 2224 pages and USERCODE 0x50524D41 and produces
4463 transactions; erase operand 0x040000 (CFG only); no 0xE4/0xF8.

On `lb`: pyftdi 0.57.2 is in the user site, so run without `python3 -I`, from `/`. The FT2232H has
no serial number; on 2026-12-10 it was `ftdi://ftdi:2232:3:1b/1` (JTAG) and `/2` (I2C). Run
`uart-lb --list` again after a re-plug. A read-only level check of channel B showed all pins high.

## 5. Board facts used

- LEDs XLED0..XLED7 at G1, H2, J2, F4, H1, J1, G3, G4, active low (FPGA-EB-02073 v1.1 Table 7.3;
  the local v1.0 table differs; proven on this board by the `up_dn_cntr_xo4` project).
- SCL0/SDA0 to B12/A12 through R35/R37; FTDI channel B through R23..R25 and U10/U11, enabled by
  JP10 (LED D57).
- SPI flash U6 W25Q64JV, CS# from CSSPIN (AA3) through JP8.
- PROGRAMN is ball E15 (JP5 pin 1).

## 6. Not yet available

- JTAG SAMPLE checks (`scripts/bus_connectivity.py`, `scripts/ftdi_pin_map.py`) still have
  MachXO3 boundary-scan cell numbers. No MachXO4 BSDL is installed on `lb` (design plan O5).

## 7. Hardware tests

Not run yet (T0..T7, design plan Section 5).
