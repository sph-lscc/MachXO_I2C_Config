# Development notes: I2C_Config (MachXO4)

> This document records how the design was developed and tested and may contain references to
> the internal development environment (the build host `lb`, `/mnt/lscc` and `/mnt/tools`
> paths, the `lattice-prompt` MCP server, board serial numbers). These are not needed to use or
> rebuild the design.

Requirement, decisions and test plan: [design_plan.md](design_plan.md). Test setup:
[i2c_cfg_setup.svg](i2c_cfg_setup.svg). All work and tests: 2026-12-10.

## 1. Sources

- `src/rtl/I2C2WB_bridge.v`: FPGA-RD-02190 v1.0, unchanged except the four simulation-only
  `#100` delays removed.
- `src/rtl/i2c_cfg_core.sv`: OSCH (`NOM_FREQ "26.60"`), power-on reset, bridge, `efb_cfg`,
  REFRESH lockout (design plan D7), LEDs.
- `src/ip/efb_cfg`: generated with `radiant_ip_generate`:
  - `vlnv=latticesemi.com:module:lscc_efb:1.3.0`, `name=efb_cfg`,
    `output_dir=/mnt/lscc/devel/Claude/I2C_Config/src/ip/efb_cfg`,
    `device=LFMXO4-110HC-5BBG484C`;
  - `cfg_values`: `EFB_WB_IN:True; EFB_INTERFACE_IN:WISHBONE; EFB_WB_CLK_FREQ_TB:26.6;
    EFB_I2C1_IN:False; EFB_I2C2_IN:False; EFB_SPI_IN:False; EFB_TC_IN:False; EFB_PLL_IN:False;
    EFB_UFM_IN:False`.
  - The generated wrapper keeps `EFB_UFM_BOOT("INT_SINGLE_BOOT_CFG0")`. The boot sequence is
    set by the sysCONFIG options (bitgen reports `DUALBOOTGOLDEN EXTERNAL`), and T5/T7 show the
    dual-boot fallback working.
- `src/tb/cfg_wb_model.sv`: behavioural EFB configuration model (module `efb_cfg`), IDCODE
  0x712BE043, command set and status bits per FPGA-TN-02393 Tables 8.2 and 8.3 (erase CFG =
  operand bit 18, `0E 04 00 00`).

## 2. Build B1 (Radiant 2026.1.1)

- Project created with `radiant_build_detached(tcl_path=.../scripts/create_project.tcl)` (the
  tool reports `failed` because no build stage runs; the `.rdf` is created,
  [`logs/create_project.log`](../logs/create_project.log)).
- All three implementations are built with
  `radiant_build_detached(tcl_path=.../scripts/build.tcl)`, which activates each one
  ([`logs/build_all.log`](../logs/build_all.log)); `radiant_build_detached(rdf_path, impl=...)`
  builds only the active implementation, whatever `impl` says.
- Results, identical for all three implementations:
  - `PAR_SUMMARY` timing score setup 0.000, hold 0.000; `validate_timing` valid, constraint
    coverage 100 %, no failing endpoints at any corner;
  - 136 registers, 171 LUT4 (including the 24-bit REFRESH lockout counter); EFB 1/1, oscillator
    1/1, 19 PIO sites.
- Bitgen preference table (all images): `JTAG_PORT ENABLE`, `SDM_PORT DISABLE`,
  `MASTER_SPI_PORT ENABLE`, `I2C_PORT DISABLE`, `CONFIGURATION CFG`, `SLAVE_SPI_PORT DISABLE`,
  `DUALBOOTGOLDEN EXTERNAL`, `MCCLK_FREQ 2.08`.
- Pad report: `scl` B12 (PT27C, LVCMOS33_IN, PULLMODE UP), `sda` A12 (PT27D, LVCMOS33_BIDI,
  PULLMODE UP), LEDs G1 H2 J2 F4 H1 J1 G3 G4.
- JEDEC: `primary_a` 2248 and `primary_b` 2247 configuration pages; Feature Row
  `0000000000000000`; FEABITS string `0000010001110000` (bit 0 first, 0x0E20 on the device);
  USERCODE as set in each `.pdc`. Golden `.bit`: 36341 bytes.
- `validate_topology`: accepts only Lattice IP nodes. Run with the single IP node
  (`lscc_efb` 1.3.0, family LFMXO4): valid. The bridge (custom RTL) and OSCH (primitive) are
  outside its scope.
- Reviewed warnings:
  - bitgen 71363781 / map 61261042: "When using the Master SPI interface for configuration, it
    is recommended that the PROGRAMN, DONE and INITN pins be used". Accepted: reload is by
    REFRESH (D7).
  - Synplify pruning of `wb_adr` bits: the bridge only uses addresses 0x70, 0x71 and 0x73.
  - EFB wrapper: unused tamper/APB wires removed; unused EFB I2C/SPI I/O instances ignored.
  - MT246 "Blackbox EFB is missing a user supplied timing model".
  - I2C2WB_bridge.v line 278: 9-bit expression truncated to 8 (FPGA-RD-02190 code, unchanged).

### Rebuild with `wb_one_access` (2026-12-10, design plan O9)

Same command ([`logs/build_all.log`](../logs/build_all.log)), branch `fix/wb_single_access`:

- All three implementations: setup and hold 0 failing endpoints at every corner (worst setup
  slack 24.6..25.7 ns at 37.6 ns), constraint coverage 100 %; `validate_timing` valid (it reads
  the last-built `primary_b`; `golden` and `primary_a` checked in their own `.twr`).
- 147 registers (+11: `done`, `m_stb_q`, `rd_q[7:0]`, `err`), 175 LUT4.
- JEDEC: `primary_a` 2256 and `primary_b` 2260 configuration pages; golden `.bit` 36539 bytes.
- `validate_topology` (`lscc_efb` 1.3.0 node): valid.
- Warning set identical to the earlier build.

## 3. Simulation

### S1: RTL simulation with the behavioural EFB model

`simulate_rtl_detached(work_dir=.../sim, sim_dir=.../sim/rtl, device=lfmxo4,
sim_filelist=.../sim/rtl_filelist.f, top=tb_i2c_cfg, skip_validate=true, clean=true)`:
`TEST PASSED`, 0 errors, 0 warnings ([`logs/sim_rtl.log`](../logs/sim_rtl.log)).

- At 100 and 400 kHz: IDCODE 0x712BE043, address 0x41 ignored, USERCODE, erase, 4-page program,
  single-page read-back, DONE, USERCODE after update `PRMB`, REFRESH.
- REFRESH lockout (testbench step T5, `defparam dut.u_core.REFRESH_LOCK_BIT = 14`, about
  0.6 ms): after REFRESH `refresh_lock` is set, an IDCODE frame to 0x40 is NACKed with no frame
  reaching the EFB model, and IDCODE answers again after the lockout: `T5 address NACKed, no
  access during lockout (ok)`, `T5 IDCODE after lockout = 712be043 (ok)` at both rates.
- 2026-12-10, with `wb_one_access` between the bridge and the model (O9): `TEST PASSED`,
  0 errors, 0 warnings; the REFRESH lockout now counts writes on the adapter's `efb_done`.

### S2: EFB WISHBONE cycle length with the Lattice EFB model

`simulate_rtl_detached(work_dir=.../sim, sim_dir=.../sim/efb_ack, device=lfmxo4,
sim_filelist=.../sim/efb_ack_filelist.f, top=tb_efb_ack, skip_validate=true, clean=true)`:
`TEST PASSED` ([`logs/sim_efb_ack.log`](../logs/sim_efb_ack.log)).

- [`src/tb/tb_efb_ack.sv`](../src/tb/tb_efb_ack.sv) drives the generated `efb_cfg` (Lattice
  `lfmxo4` EFB model) first with standard WISHBONE (wait for ack), then with the bridge's timing
  (STB for two clocks, data sampled on the second edge, ack ignored).
- Result: all 10 accesses (writes to 0x70 and 0x71, reads of 0x73) acknowledged after 2 clocks;
  both timings read the same ID. The bridge's assumption holds; no `ack` wait is needed.
- 2026-12-10 (design plan O9): the test now fails on an acknowledge on the first edge (the
  EFB would complete the access on edge 1 and start a second one on edge 2, so bytes are written
  or read twice; the earlier version accepted this case), on no acknowledge by the second edge,
  and on an acknowledge after STB is released. Re-run: `TEST PASSED`, all 10 bridge accesses
  acknowledged on edge 2 only. The three vopt warnings (unconnected `GSR` ports) are unchanged
  from the earlier run.
- 2026-12-10, with `wb_one_access` (O9), the test is in three parts:
  1. EFB model behind the adapter: IDCODE identical with both timings, 20 EFB accesses for
     20 strobes, all bridge-timing accesses acknowledged on edge 2, error flag low.
  2. Behavioural slave behind the adapter, acknowledge after 1 clock: 6 accesses for 6 strobes,
     writes 11 22 33, reads A0 A1 A2, error flag low; after 2 clocks: the same; after 3 clocks:
     no access completes, error flag set.
  3. Negative control, 1-clock slave without the adapter: 12 accesses for 6 strobes, writes
     11 11 22 22 33 33, reads A1 A3 A5 (the failure of O9), detected by the part 2 check.

  Result: `TEST PASSED`; only the three `GSR` vopt warnings.
- The model needs `PUR_INST.PURNET` at the testbench top; `lfmxo4` has no PUR model, so the
  testbench has a stub (`tb_pur_stub`).
- **Known tool issue, design check for future software releases (design plan O7):** the MachXO4
  EFB simulation model may not return the correct device ID; it was ported incorrectly from the
  MachXO3 EFB model (user). Radiant 2026.1.1 returns 0x012B2043, not 0x712BE043. A fix is
  scheduled for a release not yet known. Re-run S2 with each new Radiant release; once the model
  returns 0x712BE043, make `tb_efb_ack` require it.

## 4. Host tool and board access

- [`scripts/xo4_cfg_i2c.py`](../scripts/xo4_cfg_i2c.py): commands and behaviour in the Readme,
  "Host programming tool". REFRESH wait basis: tREFRESH 5.2 ms typical, worst case 1.75 x
  (FPGA-DS-02125 Table 3.25; FPGA-TN-02393 flow "Delay 1.75x"); golden fallback: 36 KB `.bit` at
  MCCLK 2.08 MHz is about 0.14 s; default wait 300 ms.
- On `lb`: pyftdi 0.57.2 is in the user site, so run without `python3 -I`, from `/`, for example
  `ssh.exe lb 'cd / && python3 /mnt/lscc/devel/Claude/I2C_Config/scripts/xo4_cfg_i2c.py --url
  ftdi://ftdi:2232:3:20/2 usercode'`.
- The FT2232H has no serial number. Its USB address changed with every power cycle (last:
  `ftdi://ftdi:2232:3:20/1` JTAG, `/2` I2C); look it up with `uart-lb --list` first.
- Radiant Programmer: the board is cable port `FTUSB-2` (`radiant_device_detect`; `FTUSB-0` is
  another board). Chain files run by hand on `lb` with
  `/mnt/tools/lscc/radiant/2026.1.1/programmer/bin/lin64/programmerc scripts/xcf/run_xcf.tcl
  <xcf> FTUSB-2`; the verdict is in `~/.config/LatticeSemi/DiamondNG/programmer.log` on `lb`,
  whose new lines are appended to each test log.
- Feature Row in the Programmer (`ispVM_031.xdf`, algorithm `XO4LF.svp`, Programmer 2026.1.1):
  memory type `Advanced Security Keys Programming`, access mode `Feature Rows Programming`.
  `Program Feature Row` runs ISC_ERASE with operand 0x02 (Feature Row only) and programs the
  Feature Row; CFG is untouched. `Erase Feature Row` would also erase CFG and is not used.
  `Verify Feature Row` is refused for the LFMXO4-110HC and `Read Feature Row` does not print the
  value, so the Feature Row is verified over I2C (`verify --jed`).
- `Erase Only` on the FLASH memory type runs ISC_ERASE operand 0x0E (Feature Row, CFG and UFM).
- A read-only JTAG state read (IDCODE, USERCODE 0xC0, status 0x3C) with pyftdi on channel A was
  used next to the I2C reads in T3..T7 (`/tmp/jtagdiag.py` on `lb`, not part of the project).

## 5. Board facts used

- LEDs XLED0..XLED7 at G1, H2, J2, F4, H1, J1, G3, G4, active low (FPGA-EB-02073 v1.1 Table 7.3;
  proven on this board by the `up_dn_cntr_xo4` project).
- JP8 and JP10 are installed (user).
- SCL0/SDA0 to B12/A12 through R35/R37 and to K1/K2 through R98/R97; FTDI channel B through
  R23..R25 and U10/U11, enabled by JP10 (LED D57). The ASC device U7 on the same bus answers at
  0x60 (the board guide does not state its address).
- SPI flash U6 W25Q64JV (vendor `WinBond`, 8-pin SOIC, JEDEC ID 0x16 in the Programmer
  database `ispVM_008.xdf`), CS# from CSSPIN (AA3) through JP8.
- PROGRAMN is ball E15 (JP5 pin 1); not used (D7).

## 6. Documents (downloaded from the Lattice web site)

- FPGA-EB-02073 v1.1 (MachXO4 Development Board User Guide): LEDs (Table 7.3), global I2C bus
  (Table 6.2).
- FPGA-DS-02125 v1.0 (MachXO4 Family Data Sheet): tREFRESH.
- FPGA-MD-02108 v1.0 (BSDL), `LFMXO4_110HC_CABGA484.bsm`: IR 8, IDCODE 0xE0 (value
  0x712BE043), SAMPLE 0x1C, BSR 760; cells B12/PT27C 671 (control 670), A12/PT27D 669 (control
  668), K1/PL14B 83, K2/PL14A 81.
- FPGA-TN-02393 v1.3, FPGA-TN-02403 v1.1, FPGA-IPUG-02287 v1.1, FPGA-TN-02391 v1.1.

## 7. Hardware tests

Each hardware write was confirmed by the user before it ran. Status values are decoded with
FPGA-TN-02393 Table 8.3: 0x00080100 = DONE, SDM EN (booted from internal flash);
0x00600100 = DONE, Std Preamble, SPIm Fail 1 (booted the golden image after a primary failure).

| Test | Command (host tool on `lb` unless noted) | Result | Log |
| :-- | :-- | :-- | :-- |
| T0 | `bus_connectivity.py --jtag <url>/1 --i2c <url>/2` | IDCODE 0x712BE043; lines idle high; FTDI SCL low reaches B12 and K1 only, SDA low reaches A12 and K2 only; `RESULT: PASS` | [`t0_bus_connectivity.log`](../logs/t0_bus_connectivity.log) |
| T1 | `programmerc run_xcf.tcl t1_golden_spi.xcf FTUSB-2` (JTAG2SPI, `Erase,Program,Verify`, 0x00010000..0x0002FFFF, TCK divider 10) | `JTAG Chain Verification. No Errors`, flash ID, erase, program, verify, `Operation: successful.` (6 s) | [`t1_program_golden.log`](../logs/t1_program_golden.log), [`t1_detect/`](../logs/t1_detect/) |
| T2 | `programmerc run_xcf.tcl t2_erase_flash.xcf FTUSB-2` (`Erase Only`); power cycle; `lines`, `bus_connectivity.py`, `idcode`, `usercode`, `status`, `featurerow`, `scan` | Erase `Operation: successful.`; IDCODE 0x712BE043 through the hardened port; USERCODE 0, status 0; `scan` 0x40, 0x41, 0x43 (hardened port) and 0x60 (ASC); lines idle high after every command | [`t2_erase_flash.log`](../logs/t2_erase_flash.log), [`t2_i2c_checks.log`](../logs/t2_i2c_checks.log) |
| T3 | `program --jed primary_a.jed --verify` (hardened port) | Erase status 0x00000E09; 2248 pages in 79.1 s; 0 different; status 0x00080F09 (DONE 1, fail 0); 9181 transactions | [`t3_program_primary_a.log`](../logs/t3_program_primary_a.log), [`_tx`](../logs/t3_program_primary_a_tx.log) |
| T3 | `programmerc run_xcf.tcl t3_read_feature_row.xcf`, then `t3_program_feature_row.xcf` | Both `Operation: successful.`; leaving programming mode boots `primary_a` | [`t3_read_feature_row.log`](../logs/t3_read_feature_row.log), [`t3_program_feature_row.log`](../logs/t3_program_feature_row.log) |
| T3 | `usercode`, `status`, `scan`; `verify --jed primary_a.jed` (soft target) | `PRMA`, status 0x00080100; `scan` 0x40 and 0x60 only (hardened port off); Feature Row `0000000000000000` / FEABITS `0e20` same; 2248 pages 0 different | [`t3_after_feature_row.log`](../logs/t3_after_feature_row.log), [`t3_verify_soft_target.log`](../logs/t3_verify_soft_target.log) |
| T3 | `refresh` | `PRMA` after 300 ms; status 0x00080100 | [`t3_refresh.log`](../logs/t3_refresh.log) |
| T4 | `program --jed primary_b.jed --verify` (soft target, `primary_a` running) | 2247 pages in 79.2 s; 0 different; status 0x00080F09; USERCODE stays `PRMA` until a reload | [`t4_program_primary_b.log`](../logs/t4_program_primary_b.log), [`_tx`](../logs/t4_program_primary_b_tx.log) |
| T4 | `refresh` | **`PRMB`**; status 0x00080100; JTAG USERCODE 0x50524D42 | [`t4_refresh.log`](../logs/t4_refresh.log) |
| T5 | `erase` (soft target, `primary_b` running) | Status 0x00000E09 after the erase; afterwards 0x00000109 (SDM EN clear) | [`t5_erase_cfg.log`](../logs/t5_erase_cfg.log) |
| T5 | `refresh` | **`GLD1`**; status 0x00600100 (SPIm Fail 1, Std Preamble, error code 0); the golden image's soft target answers at 0x40 | [`t5_refresh.log`](../logs/t5_refresh.log) |
| T6 | `program --jed primary_a.jed --verify` (golden image's soft target) | 2248 pages in 79.0 s; 0 different; status 0x00680F09 | [`t6_program_primary_a.log`](../logs/t6_program_primary_a.log), [`_tx`](../logs/t6_program_primary_a_tx.log) |
| T6 | `refresh` | **`PRMA`**; status 0x00080100 (SPIm Fail 1 cleared) | [`t6_refresh.log`](../logs/t6_refresh.log) |
| T7 | `program --jed primary_b.jed --stop-after 1000` (`primary_a` running) | 1000 of 2247 pages, no USERCODE, no DONE; status 0x00000E09 at the stop, 0x00000109 afterwards | [`t7_partial_primary_b.log`](../logs/t7_partial_primary_b.log), [`_tx`](../logs/t7_partial_primary_b_tx.log) |
| T7 | `refresh` | **`GLD1`**; status 0x00600100 | [`t7_refresh.log`](../logs/t7_refresh.log) |

Notes:
- After every command SCL and SDA were idle high, and JTAG reads of USERCODE and status agreed
  with the I2C reads.
- T7 stops the update cleanly before DONE; it does not model a power loss during an I2C
  transfer.
- Board state at the end of the first test run: golden image running, partial `primary_b` in
  internal flash, Feature Row programmed. Step 11 of the Readme ("Recovery from the golden
  image") returns the board to `primary_a`.

### Retest with `wb_one_access` (2026-12-10, design plan O9)

Images from the rebuild with `wb_one_access`, branch `fix/wb_single_access`. The board is shared
with another project; it was available only to this project for the retest, and the user accepted
every board modification. FTDI URL `ftdi://ftdi:2232:3:20/2`, JTAG `FTUSB-2`.

| Test | Command | Result | Log |
| :-- | :-- | :-- | :-- |
| T1 | `programmerc run_xcf.tcl t1_golden_spi.xcf FTUSB-2` | `JTAG Chain Verification. No Errors`, erase, program, verify, `Operation: successful.` (6 s); new `.bit` (36539 bytes) | [`o9_t1_program_golden.log`](../logs/o9_t1_program_golden.log) |
| - | `lines`, `usercode`, `status` (read-only), then `refresh` | Before: DONE 0 (FPGA cleared by the JTAG-to-SPI programming). After REFRESH: USERCODE **`PTMA`**, status 0x00080100: the internal flash had been reprogrammed with another project's image since T7, so the device booted it instead of falling back to the golden image | [`o9_t1_refresh.log`](../logs/o9_t1_refresh.log) |
| T6 (from `PTMA`) | `program --jed primary_a.jed --verify` through the `PTMA` image's soft target | 2256 pages in 79.5 s; 0 different; status 0x00080F09 | [`o9_t6a_program_primary_a.log`](../logs/o9_t6a_program_primary_a.log), [`_tx`](../logs/o9_t6a_program_primary_a_tx.log) |
| - | `refresh`, `status`, `verify --jed primary_a.jed` | **`PRMA`**, status 0x00080100; Feature Row `0000000000000000` / FEABITS `0e20` same as the JEDEC (the other project left them unchanged); 2256 pages 0 different | [`o9_t6a_refresh_verify.log`](../logs/o9_t6a_refresh_verify.log) |
| T5 | `erase`, `status`, `refresh`, `status` (`primary_a` running) | Erase status 0x00000E09, then 0x00000109; after REFRESH **`GLD1`** (new golden image), status 0x00600100 | [`o9_t5_erase_refresh.log`](../logs/o9_t5_erase_refresh.log) |
| T6 | `program --jed primary_a.jed --verify` (golden image's soft target), `refresh` | 2256 pages in 79.3 s; 0 different; status 0x00680F09; after REFRESH **`PRMA`**, status 0x00080100 | [`o9_t6_program_primary_a.log`](../logs/o9_t6_program_primary_a.log), [`_tx`](../logs/o9_t6_program_primary_a_tx.log) |
| T7 | `program --jed primary_b.jed --stop-after 1000` (`primary_a` running), `refresh` | 1000 of 2260 pages, no USERCODE, no DONE; status 0x00000E09 at the stop, 0x00000109 afterwards; after REFRESH **`GLD1`**, status 0x00600100 | [`o9_t7_partial_refresh.log`](../logs/o9_t7_partial_refresh.log), [`_tx`](../logs/o9_t7_partial_primary_b_tx.log) |
| - | `program --jed primary_a.jed --verify` (golden image), `refresh` | 0 different; **`PRMA`**, status 0x00080100 | [`o9_final_primary_a.log`](../logs/o9_final_primary_a.log) |

- All status values equal those of the first test run; SCL and SDA were idle high after every
  command.
- Every byte through both new soft targets (golden and `primary_a`) arrived once: the frames,
  the read-back (0 different over 2256 pages, three times) and the USERCODE and status reads
  were all correct.
- XLED7 blinks at the slow (normal) rate with `primary_a` running after the retest (user): the
  `wb_one_access` error flag is low.
- Board state at the end of the retest: `primary_a` running (internal flash), new golden image
  in SPI flash at 0x010000, Feature Row unchanged.

## 8. Corrections made during development

| Correction | Reason |
| :-- | :-- |
| REFRESH lockout added to `i2c_cfg_core.sv`; host tool waits 300 ms after REFRESH | Any configuration access during tREFRESH aborts the refresh and leaves the device unprogrammed (FPGA-IPUG-02287 Table 6.15) |
| False paths for the SCL/SDA inputs, the SDA output and the LEDs in `i2c_cfg.sdc` | They are asynchronous by design (the bridge oversamples SCL/SDA); without them constraint coverage was 96.5 % |
| `tb_efb_ack` compares the two WISHBONE timings instead of the IDCODE value; PUR stub added | Known EFB model issue (O7); the `lfmxo4` library has no PUR model |
| `scan` uses address + write probes; every command checks that SCL/SDA are idle first; new `lines` command | A read probe at 0x40 on the blank device is a "blind read" (FPGA-TN-02393 Section 6.5) and left the hardened port stretching SCL until power-off; pyftdi on the FT2232H cannot follow clock stretching |
| Feature Row and FEABITS from the JEDEC `E` field are read bit 0 first (`Jedec.e_field_bytes`) | The device returns 0x0E20 for the string `0000010001110000`, programmed by the Radiant Programmer from the same file; FPGA-TN-02393 does not state the order |
| `verify` compares the Feature Row in transparent mode; `featurerow` documented as not valid outside it | Outside configuration mode the reads return `00000000ffffffff` / `ffff` |
| Feature Row verified over I2C, not with the Programmer | `Verify Feature Row` is refused for the LFMXO4-110HC |
| New host tool commands `erase` and `program --stop-after` | Needed for T5 and T7 |
| `wb_one_access` between the bridge and the EFB; REFRESH lockout counts writes on its `efb_done`; error flag on XLED7 (8 times faster blink) | Design plan O9: with an EFB that acknowledges in the first clock, the bridge's fixed two-clock strobe gave two accesses per byte |
| `status` also decodes SDM EN, SPIm Fail 1 and the error code | To show which image booted and why (FPGA-TN-02393 Table 8.3) |
