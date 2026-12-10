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
- `src/rtl/i2c_cfg_core.sv`: OSCH (`NOM_FREQ "26.60"`), power-on reset, bridge, `efb_cfg`,
  REFRESH lockout (added 2026-12-10, design plan D7), LEDs.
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
  ([`logs/build_all.log`](../logs/build_all.log)).
- Results, identical for all three implementations:
  - `PAR_SUMMARY` timing score setup 0.000, hold 0.000; `validate_timing` valid, constraint
    coverage 100 %, no failing endpoints at any corner;
  - first build (2026-12-10 09:14): 109 registers, 128 LUT4; rebuild with the REFRESH lockout
    (09:29): 136 registers, 171 LUT4 (the 27 extra registers are the 24-bit lockout counter and
    its flags, so map kept the logic); EFB 1/1, oscillator 1/1, 19 PIO sites.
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
read-back, DONE, USERCODE after update `PRMB`, REFRESH.

T5 since the REFRESH lockout (D7): after REFRESH, `refresh_lock` must be set, an IDCODE frame to
0x40 must be NACKed with no frame reaching the EFB model, and IDCODE must answer again after the
lockout (`defparam dut.u_core.REFRESH_LOCK_BIT = 14`, about 0.6 ms). Result: `T5 address NACKed,
no access during lockout (ok)` and `T5 IDCODE after lockout = 712be043 (ok)` at both rates,
`TEST PASSED`.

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
`lscc/primary_a/i2c_cfg_primary_a.jed` parses 2224 pages and USERCODE 0x50524D41; erase operand
0x040000 (CFG only); no 0xE4/0xF8.

REFRESH (D7): `do_refresh()` sends 0x79 00 00, keeps the bus idle for `--refresh-wait` ms (default
300) and then polls USERCODE for up to 2 s. Basis: tREFRESH 5.2 ms typical, worst case 1.75 x
(FPGA-DS-02125 Table 3.25; FPGA-TN-02393 flow "Delay 1.75x"); golden fallback: 36 KB `.bit` at
MCCLK 2.08 MHz is about 0.14 s.

On `lb`: pyftdi 0.57.2 is in the user site, so run without `python3 -I`, from `/`. The FT2232H has
no serial number; on 2026-12-10 it was `ftdi://ftdi:2232:3:1b/1` (JTAG) and `/2` (I2C). Run
`uart-lb --list` again after a re-plug. A read-only level check of channel B showed all pins high.

## 5. Board facts used

- LEDs XLED0..XLED7 at G1, H2, J2, F4, H1, J1, G3, G4, active low (FPGA-EB-02073 v1.1 Table 7.3;
  proven on this board by the `up_dn_cntr_xo4` project).
- JP8 and JP10 are installed (user, 2026-12-10).
- SCL0/SDA0 to B12/A12 through R35/R37; FTDI channel B through R23..R25 and U10/U11, enabled by
  JP10 (LED D57).
- SPI flash U6 W25Q64JV, CS# from CSSPIN (AA3) through JP8.
- PROGRAMN is ball E15 (JP5 pin 1).

## 6. Downloaded documents (2026-12-10)

From the Lattice web site (product pages MachXO4 and MachXO4 Development Board), as decided by the
user for O2 and O5:
- FPGA-EB-02073 v1.1 (document id 55014), replaces v1.0. Confirms LEDs (Table 7.3) and the global
  I2C bus (Table 6.2): SCL0/SDA0 reach B12/A12 (R35/R37) and K1/K2 (R98/R97, fitted 0-ohm,
  for ASC programming).
- FPGA-DS-02125 v1.0 (id 54749): tREFRESH.
- FPGA-MD-02108 v1.0 (id 55028), BSDL zip; `LFMXO4_110HC_CABGA484.bsm` stored. IR 8, IDCODE 0xE0
  (value 0x712BE043), SAMPLE 0x1C, BSR 760; cells B12/PT27C 671, A12/PT27D 669, K1/PL14B 83,
  K2/PL14A 81. `scripts/bus_connectivity.py` and `scripts/ftdi_pin_map.py` retargeted (URLs now
  arguments, bus:address form).

## 7. Hardware tests

### T0: read-only checks (2026-12-10): passed

`uart-lb --list`: the board's FT2232H is `ftdi://ftdi:2232:3:1b/1` (JTAG) and `/2` (I2C). Then on
`lb`: `cd / && python3 .../scripts/bus_connectivity.py --jtag ftdi://ftdi:2232:3:1b/1 --i2c
ftdi://ftdi:2232:3:1b/2` ([`logs/t0_bus_connectivity.log`](../logs/t0_bus_connectivity.log)):
- IDCODE 0x712BE043 (silicon value, as expected); USERCODE 0x00000000 (the design that was on
  the board, not one of ours);
- released: FTDI and FPGA B12/A12/K1/K2 all high (board pull-ups);
- FTDI SCL low: B12 and K1 low, A12 and K2 high; FTDI SDA low: A12 and K2 low, B12 and K1 high;
  released again: all high. `RESULT: PASS`.
- Other boundary cells that changed (81, 89, 97, 99, 107 apart from the bus pins) belong to the
  running design and are not bus pins.

### T1: golden image to SPI flash (2026-12-10): passed

User approval: "Proceed". `radiant_device_detect` (read-only): the MachXO4 board is `FTUSB-2`
(IDCODE 0x712BE043); `FTUSB-0` is another board (0x310F1043). Chain file
[`scripts/xcf/t1_golden_spi.xcf`](../scripts/xcf/t1_golden_spi.xcf): `JTAG2SPI`, FPGA loader
`Enable SPI` (SRAM, Direct Programming), flash WinBond W25Q64JV, 8-pin SOIC (JEDEC ID 0x16,
programmer database `ispVM_008.xdf`), `Erase,Program,Verify`, `i2c_cfg_golden.bit` (36341 bytes)
at 0x00010000, EndAddress 0x0002FFFF (two 64 KB sectors), TCK divider 10 (2.73 MHz). Run on `lb`:
`programmerc scripts/xcf/run_xcf.tcl scripts/xcf/t1_golden_spi.xcf FTUSB-2`
([`logs/t1_program_golden.log`](../logs/t1_program_golden.log)): open/set/run all 0,
`JTAG Chain Verification. No Errors`, flash ID check, erase, program, verify, `Operation:
successful.` (6 s).

Note: `Enable SPI` loads the SPI loader into SRAM, replacing the running design until the next
power cycle or refresh. The internal flash and the Feature Row were not changed.

### T2: erase to a blank device (2026-12-10): passed (after a host tool fix)

User approval: "proceeed". The programmer algorithm `XO4LF.svp` (Programmer 2026.1.1,
`data/vmdata/database/MachNG`) implements `Erase Only` as `DIRECT_FLASH_ERASE`: JTAG ISC_ERASE
with operand 0x0E (Feature Row, CFG and UFM). `Erase CFG Only` and `Erase CFG and EBR Only` exist
for later. Chain file [`scripts/xcf/t2_erase_flash.xcf`](../scripts/xcf/t2_erase_flash.xcf) (FLASH,
Direct Programming, `Erase Only`, FTUSB-2, TCK divider 10)
([`logs/t2_erase_flash.log`](../logs/t2_erase_flash.log)): `Number of Loop = 375/4500`,
`Operation: successful.` (6 s).

Read-only I2C checks right after the erase, without a power cycle
([`logs/t2_i2c_checks.log`](../logs/t2_i2c_checks.log)): `scan` (address+R probes) reports
acknowledges at 0x40 and 0x41, but every write to 0x40 or 0x41 is NACKed at the address byte, so
IDCODE, USERCODE, status and Feature Row reads fail. Probable cause: the device is still in the
JTAG programming state left by the erase (JTAG has priority over the I2C configuration port);
the plan's check is for a blank device after power-up. Next: power cycle by the user, then repeat
the read-only checks.

After the power cycle (user: "Board power cycled, run the I2C checks"):
- The FT2232H re-enumerated from USB address 3:1b to 3:1f (no serial number), so the first run
  ([`logs/t2_i2c_checks_2.log`](../logs/t2_i2c_checks_2.log), overwritten by the second) only
  reported `No USB device matches URL`. With `ftdi://ftdi:2232:3:1f/2`: the same result as before
  the power cycle. `scan` acknowledges 0x40 and 0x41 (address + R), every write to 0x40/0x41 is
  NACKed at the address byte. So the JTAG programming state was not the cause.
- JTAG, read-only ([`logs/t2_jtag_state.log`](../logs/t2_jtag_state.log)): IDCODE 0x712BE043,
  USERCODE 0, status 0 (DONE = 0), Feature Row 0, FEABITS 0. The device is blank and unconfigured:
  with the Feature Row erased it does not boot the golden image from SPI flash, so the hardened
  configuration target is the only target at 0x40, as planned.
- Speed sweep 10/50/100/400 kHz ([`logs/t2_i2c_speed.log`](../logs/t2_i2c_speed.log)): now 0x40..0x43
  NACK both write and read probes, and IDCODE NACKs, at every speed.
- Bus check repeated ([`logs/t2_bus_connectivity.log`](../logs/t2_bus_connectivity.log)): with the
  FTDI released, **SCL is low** at the FTDI, B12 and K1 (T0: all high); SDA is high and still
  follows the FTDI. The B12 control cell 670 reads 0 (BC_7 cell 671 is disabled by 1, FPGA-MD-02108),
  so the FPGA drives B12 low itself; A12 (control 668 = 1) is not driven. The hardened I2C
  target is stretching SCL and does not release it.
- Cause, most probable: the `scan` read probe at 0x40 is a "blind read". FPGA-TN-02393 Section
  6.5: after boot the Rx FIFO output holds random data, and a valid read command must be sent
  before a read. `scan` was the first transaction after power-up in both runs. pyftdi on the
  FT2232H drives SCL and cannot follow clock stretching, so once the target stretches, every
  later transfer fails. FPGA-TN-02393 Table 6.5 also notes that the target addresses may ACK
  under all circumstances, so the read ACKs did not mean the port was working.
- Host tool changes ([`scripts/xo4_cfg_i2c.py`](../scripts/xo4_cfg_i2c.py)): `scan` now uses
  address + W probes (no data, no read); new `lines` command reports SCL/SDA with the FTDI pins
  released; every bus command first checks that both lines are idle high and stops (exit code 3)
  otherwise. Checked on the board: `lines` reports `SCL=0 SDA=1/1` and `idcode` refuses to start.
- Recovery: a power cycle (the SCL stretch survives the FTDI release; nothing in the planned
  read-only set clears it). Proposed order after the power cycle: `lines`; `bus_connectivity.py`
  (SAMPLE, expect PASS); `idcode` as the first transaction (command first, then read), then
  `lines`; then `usercode`, `status`, `featurerow`, each followed by `lines`. If SCL is held low
  again after a valid command, the FT2232H cannot be the master for the hardened port (no clock
  stretching), which is a test-setup limitation to resolve before T3.

Second power cycle (user: "Done"); the FT2232H is now at USB address 3:20
(`ftdi://ftdi:2232:3:20/1` and `/2`). Read-only checks with the fixed tool, `lines` after each
([`logs/t2_i2c_checks_3.log`](../logs/t2_i2c_checks_3.log)):
- `lines` before any traffic: SCL = 1, SDA = 1; `bus_connectivity.py`: `RESULT: PASS`.
- `idcode` (first transaction, E0 00 00 00 then read): **0x712BE043**; `usercode` 0x00000000;
  `status` 0x00000000 (DONE 0, busy 0, fail 0); `featurerow`: Feature Row `00000000ffffffff`,
  FEABITS `ffff`. SCL and SDA idle high after every command: the target does not hold SCL after
  a valid command, so the FT2232H master is adequate for the hardened port.
- `scan` with write probes: acknowledges 0x40, 0x41, 0x43 and 0x60, and SCL stays high; IDCODE
  answers again after it. 0x40..0x43 are the EFB targets of FPGA-TN-02393 Table 6.5 (0x42, the
  user-mode secondary controller, does not answer on the blank device). 0x60 is another device
  on the global bus, probably the ASC device (U7) connected to SCL0/SDA0 through R97/R98; the
  board guide does not give its address. It does not overlap the 0x40..0x43 range.
- The JTAG reads of the Feature Row and status returned 0 earlier because they were sent without
  ISC_ENABLE; the I2C values above are the valid ones.
- Conclusion: T2 passed. The earlier failures were caused by the read probe of the old `scan`
  (O8 closed).

### T3: primary_a through the hardened I2C port (2026-12-10): passed

Step 1, CFG programming (user: "proceed"): `xo4_cfg_i2c.py --url ftdi://ftdi:2232:3:20/2 --log
logs/t3_program_primary_a_tx.log program --jed lscc/primary_a/i2c_cfg_primary_a.jed --verify`
([`logs/t3_program_primary_a.log`](../logs/t3_program_primary_a.log), transaction log
[`logs/t3_program_primary_a_tx.log`](../logs/t3_program_primary_a_tx.log)):
- IDCODE 0x712BE043; transparent mode; erase CFG (`0E 04 00 00`, operand 0x040000): status
  0x00000E09 (enabled, not busy, no fail).
- 2248 pages programmed in 79.1 s at 100 kHz (about 35 ms per page); read-back with single-page
  reads: 2248 pages, 0 different; final status 0x00080F09 (DONE = 1, fail = 0); 9181 I2C
  transactions; exit code 0; SCL/SDA idle high afterwards.
- The Feature Row read in transparent mode returned `0000000000000000` / FEABITS `0000`, whereas
  the same reads outside configuration mode (T2) returned `00000000ffffffff` / `ffff`. The values
  read in transparent mode are taken as the valid ones. The JEDEC file has Feature Row 0 and FEABITS
  0x0470, so the Feature Row still has to be programmed (step 2, over JTAG, O3).
- No REFRESH sent: the device still runs nothing (blank SRAM) until step 3.

Step 2 preparation, O3 (read-only):
- `ispVM_031.xdf` (Programmer 2026.1.1, `MachNG`), device LFMXO4-110HC: the Feature Row is under
  memory type `Advanced Security Keys Programming`, access mode `Feature Rows Programming`.
- `XO4LF.svp` operations in that mode: `Read Feature Row` (Action 15), `Verify Feature Row` (98),
  `Program Feature Row` (16) and `Update Feature Row` (17); both of the last two run FLASH_ENABLE
  (offline), check the protection key, `FEATURE_ERASE`, then `FEATURE_PROGRAM_STATUS`, then
  DISABLE. Over JTAG, `FEATURE_ERASE` is ISC_ERASE with operand 0x02 (Feature Row only; T2 used
  0x0E), so CFG is untouched. `Erase Feature Row` (96) also erases CFG and is not used.
- Chain files from the T2 file with only the memory type, access mode and operation changed:
  [`scripts/xcf/t3_read_feature_row.xcf`](../scripts/xcf/t3_read_feature_row.xcf),
  [`t3_program_feature_row.xcf`](../scripts/xcf/t3_program_feature_row.xcf),
  [`t3_verify_feature_row.xcf`](../scripts/xcf/t3_verify_feature_row.xcf).
- `Read Feature Row` run ([`logs/t3_read_feature_row.log`](../logs/t3_read_feature_row.log)):
  `JTAG Chain Verification. No Errors`, `Operation: successful.` The protection-key check passed
  without any setup filled in by a Programmer scan, so O3 is closed. The Programmer does not
  print the value read.

Step 2, Feature Row over JTAG (user: "proceed"):
- `programmerc scripts/xcf/run_xcf.tcl scripts/xcf/t3_program_feature_row.xcf FTUSB-2`
  ([`logs/t3_program_feature_row.log`](../logs/t3_program_feature_row.log)): `JTAG Chain
  Verification. No Errors`, `Program Feature Row`, `Operation: successful.` (10 s).
- `Verify Feature Row` ([`logs/t3_verify_feature_row.log`](../logs/t3_verify_feature_row.log)):
  refused by the Programmer, "Operation Verify Feature Row: is invalid for the LFMXO4-110HC
  Device" (the operation is in `XO4LF.svp` but not offered for this device). The Feature Row was
  verified over I2C instead (below).
- Leaving programming mode booted primary_a from internal flash
  ([`logs/t3_after_feature_row.log`](../logs/t3_after_feature_row.log)): JTAG USERCODE 0x50524D41,
  status 0x00080100 (DONE = 1); over I2C USERCODE `PRMA`, IDCODE 0x712BE043, status DONE = 1;
  `scan` now acknowledges only 0x40 and 0x60 (0x41 and 0x43 are gone: the hardened port is
  disabled by `I2C_PORT=DISABLE`, and the soft target answers 0x40).
- `verify --jed lscc/primary_a/i2c_cfg_primary_a.jed` through the soft target (read-only,
  transparent mode; the tool now also compares the Feature Row in `verify`):
  first run ([`logs/t3_verify_soft_target.log`](../logs/t3_verify_soft_target.log)): 2248 pages,
  0 different, but FEABITS device 0x0E20 against 0x0470 from the JEDEC file. 0x0470 and 0x0E20
  are bit-reversed 16-bit values: the JEDEC E field (`0000010001110000`) lists bit 0 first,
  whereas the tool had read it MSB first like the configuration rows. FPGA-TN-02393 (E field)
  does not state the order; the device value, written by the Radiant Programmer from this file,
  settles it. Tool fixed (`Jedec.e_field_bytes`). Second run
  ([`logs/t3_verify_soft_target_2.log`](../logs/t3_verify_soft_target_2.log)): Feature Row
  `0000000000000000` / FEABITS `0e20`, same; 2248 pages, 0 different; exit code 0. This also
  exercises the soft target's full read path (4502 transactions).
- Feature Row reads outside transparent mode (`featurerow` command) return the placeholder
  `00000000ffffffff` / `ffff` on both targets; only reads after `74 08 00` are valid.

Step 3, REFRESH through the soft target (user: "proceed"), `xo4_cfg_i2c.py refresh`
([`logs/t3_refresh.log`](../logs/t3_refresh.log)): USERCODE `PRMA` before; `79 00 00` sent
without NACK; bus idle 300 ms; first USERCODE poll after the wait: `PRMA`; afterwards status
0x00080100 (DONE = 1, fail = 0), IDCODE 0x712BE043 over I2C, the same values over JTAG; SCL/SDA
idle high. The reloaded image is the same one, so this run cannot show that a reload took
place; T4 shows it (USERCODE has to change from `PRMA` to `PRMB` after REFRESH).

T3 passed.

### T4: primary_b through the soft target (2026-12-10): passed

Step 1 (user: "proceed"), primary_a running: `xo4_cfg_i2c.py program --jed
lscc/primary_b/i2c_cfg_primary_b.jed --verify` ([`logs/t4_program_primary_b.log`](../logs/t4_program_primary_b.log),
transactions [`logs/t4_program_primary_b_tx.log`](../logs/t4_program_primary_b_tx.log)):
IDCODE 0x712BE043; Feature Row and FEABITS `0e20` same as the JEDEC file; erase CFG status
0x00000E09; 2247 pages in 79.2 s (the same rate as the hardened port); read-back 0 different;
final status 0x00080F09 (DONE = 1, fail = 0); 9177 transactions; exit code 0. USERCODE afterwards
is still `PRMA`: the USERCODE command returns the running image's value until a reload.

Step 2, REFRESH through the soft target (user: "proceed") ([`logs/t4_refresh.log`](../logs/t4_refresh.log)):
USERCODE `PRMA` before; `79 00 00`, bus idle 300 ms; first USERCODE poll: **`PRMB`**; status
0x00080100 (DONE = 1, fail = 0); JTAG USERCODE 0x50524D42; SCL/SDA idle high. This shows that
REFRESH sent through the soft target reloads the device from internal flash (decision D7), and
that the update through the soft target works end to end. T4 passed.

### T5: erase CFG through the soft target, REFRESH to golden (2026-12-10): passed

Step 1 (user: "proceed"), primary_b running: `xo4_cfg_i2c.py erase` (new command: transparent
mode, `0E 04 00 00`, CFG only) ([`logs/t5_erase_cfg.log`](../logs/t5_erase_cfg.log)): USERCODE
`PRMB` before; IDCODE 0x712BE043; after the erase status 0x00000E09 (busy 0, fail 0); 182
transactions (mostly busy polls); exit code 0. Afterwards USERCODE is still `PRMB` (running
image) and status 0x00000109 (DONE = 1 for the running image; bit 19, set at 0x00080100 before,
is now clear, which matches an erased flash).

Step 2, REFRESH through the soft target (user: "proceed") ([`logs/t5_refresh.log`](../logs/t5_refresh.log)):
`79 00 00`, bus idle 300 ms; first USERCODE poll: **`GLD1`** (0x474C4431); status 0x00600100;
IDCODE 0x712BE043; `scan` 0x40 and 0x60 (the golden image's soft target); JTAG USERCODE
0x474C4431, DONE = 1; SCL/SDA idle high. Status per FPGA-TN-02393 Table 8.3: bit 22 SPIm Fail 1
("primary pattern failed when dual-boot is enabled"; Section 6.3.3: set when the primary image is
fully erased), bit 21 Std Preamble (an unencrypted bitstream was loaded), bit 19 SDM EN = 0 (not
booted from internal flash), BSE error code 0. The dual-boot fallback to the golden image in SPI
flash at 0x010000 works, triggered by REFRESH. `describe_status` in the tool now decodes SDM_EN,
primary_fail and BSE. T5 passed.

### T6: primary_a from the golden image (2026-12-10): passed

Step 1 (user: "proceed"), golden running (USERCODE `GLD1`): `xo4_cfg_i2c.py program --jed
lscc/primary_a/i2c_cfg_primary_a.jed --verify` through the golden image's soft target
([`logs/t6_program_primary_a.log`](../logs/t6_program_primary_a.log), transactions
[`logs/t6_program_primary_a_tx.log`](../logs/t6_program_primary_a_tx.log)): Feature Row same;
erase status 0x00600E09; 2248 pages in 79.0 s; read-back 0 different; final status 0x00680F09
(DONE = 1, fail = 0, SDM EN = 1 again, SPIm Fail 1 still set from the last boot); 9180
transactions; exit code 0. USERCODE still `GLD1` until the reload.

Step 2, REFRESH through the golden image's soft target (user: "proceed")
([`logs/t6_refresh.log`](../logs/t6_refresh.log)): first USERCODE poll after 300 ms: **`PRMA`**;
status 0x00080100 (DONE = 1, SDM EN = 1, SPIm Fail 1 = 0, BSE 0); JTAG USERCODE 0x50524D41;
SCL/SDA idle high. Recovery from the golden image works. T6 passed.

### T7: update interrupted before DONE, REFRESH to golden (2026-12-10): passed

Step 1 (user: "proceed"), primary_a running: `xo4_cfg_i2c.py program --jed
lscc/primary_b/i2c_cfg_primary_b.jed --stop-after 1000` (new test option: stop after N pages,
leave configuration mode without USERCODE and DONE)
([`logs/t7_partial_primary_b.log`](../logs/t7_partial_primary_b.log), transactions
[`logs/t7_partial_primary_b_tx.log`](../logs/t7_partial_primary_b_tx.log)): erase CFG status
0x00000E09; 1000 of 2247 pages programmed; status at the stop 0x00000E09 (DONE 0, SDM EN 0);
`26`, `FF`; exit code 0. Afterwards USERCODE `PRMA` (running image), status 0x00000109 (DONE = 1
for the running image, SDM EN = 0: no complete image in flash). This is an update stopped
cleanly before DONE, not a power loss during an I2C transfer.

Step 2, REFRESH through the soft target (user: "proceed") ([`logs/t7_refresh.log`](../logs/t7_refresh.log)):
first USERCODE poll after 300 ms: **`GLD1`**; status 0x00600100 (DONE = 1, SDM EN = 0, SPIm
Fail 1 = 1, BSE 0); JTAG USERCODE 0x474C4431; SCL/SDA idle high. An update stopped before DONE
leaves the device recoverable: the golden image boots and its soft target answers. T7 passed.

All planned tests (S1, S2, B1, T0..T7) have passed. The board is left running the golden image,
with the partial primary_b image in internal flash.
