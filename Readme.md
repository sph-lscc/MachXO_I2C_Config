# I2C_Config: I2C configuration updates with a dual-boot golden image (MachXO4)

| Item | Value |
| :-- | :-- |
| Device | LFMXO4-110HC-5BBG484C (MachXO4), IDCODE 0x712BE043 |
| Board | MachXO4 Development Board ([FPGA-EB-02073](docs/FPGA-EB-02073-1-1-MachXO4-Development-Board-User-Guide.pdf)) |
| Software | Lattice Radiant 2026.1.1 (Synplify Pro), Questa (RTL simulation), Radiant Programmer 2026.1.1 |
| HDL | SystemVerilog (new code), Verilog-2001 (bridge from FPGA-RD-02190) |
| IP | `lscc_efb` 1.3.0 (WISHBONE configuration interface only) |
| Based on | FPGA-RD-02190, I2C to WISHBONE Configuration Interface Bridge |

Notes:
- **Two images, one update method.**
  - A golden (fail-safe) image is stored in the external SPI flash at 0x010000.
  - The primary image is stored in the internal configuration flash.
  - On a blank device, the primary image is programmed through the hardened I2C configuration
    port (address 0x40).
  - Every image contains a soft I2C target on the same pins and at the same address. It accepts
    the same configuration commands, so a running image is updated in the same way, with the same
    host tool. A reload is started with the REFRESH command.
  - If the primary image is missing or incomplete, the device boots the golden image, whose soft
    target is the recovery path.
- **Status:** built (timing met, 100 % constraint coverage), simulated and tested on the board;
  every planned test passed (see "Test summary").
- How the design was developed and tested: [`docs/development_notes.md`](docs/development_notes.md).
  The requirement, the decisions and the test plan: [`docs/design_plan.md`](docs/design_plan.md).

## Releases (git tags)

No release has been tagged yet. Tags will be named `r<Radiant version>` (for example
`r2026.1.1`), with a suffix `-<n>` for later releases on the same version.

## Test summary

All tests passed on 2026-12-10. After the `wb_one_access` change (one EFB access per bridge
strobe) the images were rebuilt and S1, S2, B1, T1, T5, T6 and T7 were repeated and passed; the
page counts below are from the first build (the rebuilt `primary_a` has 2256 pages, `primary_b`
2260). Details and logs: [`docs/development_notes.md`](docs/development_notes.md).

| Id | Test | Result |
| :-- | :-- | :-- |
| S1 | RTL simulation of the soft target with a behavioural EFB model, 100 and 400 kHz: IDCODE, address filter, USERCODE, erase, program, single-page read-back, DONE, REFRESH and REFRESH lockout | `TEST PASSED` |
| S2 | Bridge WISHBONE timing through `wb_one_access`: Lattice EFB simulation model, and slaves that acknowledge after 1, 2 and 3 clocks; negative control without the adapter | One access per strobe, correct data, error flag only for 3 clocks; double accesses detected without the adapter; `TEST PASSED` |
| B1 | Radiant build of the three images | Timing met (setup and hold score 0), 100 % constraint coverage; 147 registers, 175 LUT4 |
| T0 | Read-only: JTAG IDCODE; the FTDI I2C lines reach B12/A12 (JTAG boundary-scan SAMPLE) | IDCODE 0x712BE043; bus path proven |
| T1 | Golden image into the SPI flash at 0x010000 over JTAG | Programmed and verified |
| T2 | Erase internal flash and Feature Row over JTAG; blank device answers through the hardened I2C port | IDCODE 0x712BE043 over I2C |
| T3 | `primary_a` programmed through the hardened I2C port; Feature Row over JTAG; REFRESH through the soft target | 2248 pages, 0 different on read-back; boots `PRMA`; Feature Row verified over I2C |
| T4 | `primary_b` programmed through the soft target while `primary_a` runs; REFRESH | 0 different; USERCODE changes from `PRMA` to `PRMB` |
| T5 | Configuration flash erased through the soft target; REFRESH | Golden image boots (`GLD1`), status bit SPIm Fail 1 set |
| T6 | `primary_a` programmed through the golden image's soft target; REFRESH | 0 different; boots `PRMA` |
| T7 | Update stopped after 1000 of 2247 pages, before DONE; REFRESH | Golden image boots (`GLD1`) |

Programming the configuration flash takes about 80 s at 100 kHz, through either target.

## Test setup

![Test setup: host, FT2232H, I2C bus, MachXO4 with hardened port and soft target, SPI flash](docs/i2c_cfg_setup.svg)

- FT2232H channel B is the I2C master (pyftdi): BDBUS0 = SCL, BDBUS1/BDBUS2 = SDA, connected to the
  global bus SCL0/SDA0 through the U10/U11 switches when jumper **JP10** is installed (LED D57 on).
- SCL0/SDA0 reach balls B12/A12 (R35/R37), the dedicated I2C configuration pins. They also reach
  K1/K2 (R98/R97, unused in this design) and the ASC device U7, which answers at address 0x60.
- FT2232H channel A is the JTAG port used by the Radiant Programmer and by the boundary-scan bus
  check.
- The SPI flash (W25Q64JV) holds the golden image; its chip select needs jumper **JP8**.

## How it works

- **Dual boot** ([FPGA-TN-02393](docs/FPGA-TN-02393-1-3-MachXO4-Programming-and-Configuration-User-Guide.pdf) Section 6.3.1):
  - every image is built with `CONFIGURATION=CFG`, `MASTER_SPI_PORT=ENABLE` and
    `DUALBOOTGOLDEN=EXTERNAL`; these settings take effect through the Feature Row;
  - the device loads the primary image from internal flash; if that image is erased or its DONE
    bit is not programmed, it loads the golden image from SPI flash address 0x010000 (tests T5
    and T7). The status register then shows SPIm Fail 1 (bit 22) set and SDM EN (bit 19) clear
    (FPGA-TN-02393 Table 8.3).
- **Shared pins.**
  - The images set `I2C_PORT=DISABLE`, so B12/A12 become user I/O and the soft target uses them.
  - The hardened port therefore answers only on a blank device (Feature Row erased).
- **Soft target.**
  - `I2C2WB_bridge.v` (FPGA-RD-02190) turns I2C transactions into WISHBONE cycles on the EFB
    configuration registers ([FPGA-IPUG-02287](docs/FPGA-IPUG-02287-1-1-MachXO4-EFB-Module-IP-User-Guide.pdf)):
    - an address match after START opens a command frame (0x70 = 0x80);
    - written bytes go to 0x71 and read bytes come from 0x73;
    - STOP closes the frame (0x70 = 0x00);
    - a repeated START keeps the frame open, which gives the hardened port's
      "command, repeated START, read" format.
  - The bridge holds each WISHBONE access for two clocks and does not wait for `ack`.
    `wb_one_access` (between the bridge and the EFB) makes each of these exactly one EFB access:
    it ends the EFB strobe at the acknowledge, holds the read data, and sets a sticky error flag
    if an access is not acknowledged within the two clocks. The EFB acknowledges on the second
    clock (test S2); without the adapter, an acknowledge on the first clock would write or read
    every byte twice.
  - Clock: the internal oscillator OSCH at 26.60 MHz. The bridge needs at least 16 times the SCL
    rate.
- **Reload by REFRESH** (`79 00 00`), not by the PROGRAMN pin (`SDM_PORT=DISABLE`).
  - Any configuration access during tREFRESH aborts the refresh and leaves the device
    unprogrammed (FPGA-IPUG-02287 Table 6.15).
  - **REFRESH lockout:** when the core sees a command frame that starts with 0x79 being closed,
    it disables the soft target (`bridge_enable = 0`: it NACKs and makes no EFB access). The
    refresh then reconfigures the device; if it does not take place, the target comes back after
    2^`REFRESH_LOCK_BIT` clocks (about 315 ms).
  - The host keeps the bus idle for 300 ms after REFRESH: tREFRESH is 5.2 ms typical, 9.1 ms worst
    case from internal flash ([FPGA-DS-02125](docs/FPGA-DS-02125-1-0-MachXO4-Family-Data-Sheet.pdf)
    Table 3.25), and a fallback to the golden image in SPI flash adds about 0.15 s.
- **Feature Row:** written only over JTAG (Radiant Programmer, "Program Feature Row"), never over
  I2C, so a faulty I2C transfer cannot disable a configuration port. All images have the same
  Feature Row (FEABITS 0x0E20), so updates over I2C never need to change it.
- **Known differences from the hardened port:**
  - 7-bit addressing only, and no configuration-logic reset address (0x43);
  - transparent-mode updates only (offline mode would stop the soft target itself);
  - the target may NACK the end of a REFRESH command, because the device reloads.
- **What a derived design must keep:**
  - identical sysCONFIG settings in every image;
  - the soft target and EFB in the golden image (it is the recovery path);
  - no other use of the EFB WISHBONE configuration interface while an update runs.

### Images

| Implementation | Top | Stored in | USERCODE | LEDs |
| :-- | :-- | :-- | :-- | :-- |
| `golden` | `i2c_cfg_golden` | SPI flash at 0x010000 (`.bit`, 36341 bytes) | `GLD1` (0x474C4431) | XLED0 to XLED6 on |
| `primary_a` | `i2c_cfg_primary_a` | internal configuration flash (`.jed`, 2248 pages) | `PRMA` (0x50524D41) | XLED0 on |
| `primary_b` | `i2c_cfg_primary_b` | internal configuration flash (`.jed`, 2247 pages) | `PRMB` (0x50524D42) | XLED0, XLED1 on |

XLED7 blinks in every image (about 0.6 s per half period); it blinks 8 times faster if the
WISHBONE error flag is set. The host reads the USERCODE (command 0xC0) to see which image is
running.

### Host programming tool

[`scripts/xo4_cfg_i2c.py`](scripts/xo4_cfg_i2c.py) (Python 3, pyftdi) is the same program for both
targets (`--url ftdi://ftdi:2232:<bus>:<addr>/2`; the board's FT2232H has no serial number, and
its bus address changes after a re-plug or power cycle).

| Command | Function |
| :-- | :-- |
| `lines` | SCL and SDA levels with the FTDI pins released (no bus traffic) |
| `scan` | Address probe 0x08..0x77 with address + write only |
| `idcode`, `usercode`, `status` | Read-only queries; `status` decodes DONE, busy, fail, SDM EN, SPIm Fail 1 and the error code |
| `featurerow` | Feature Row and FEABITS outside configuration mode (see note below) |
| `program --jed F [--verify] [--refresh]` | Transparent-mode update: erase the configuration flash only (`0E 04 00 00`), program, read back one page at a time, then USERCODE and DONE last |
| `verify --jed F` | Read back and compare the Feature Row and the configuration flash (read-only) |
| `erase` | Erase the configuration flash only; the running image keeps running |
| `refresh` | REFRESH, bus idle for `--refresh-wait` ms (default 300), then USERCODE |
| `program ... --stop-after N` | Test only: stop after N pages without USERCODE and DONE |

- Before every command the tool checks that SCL and SDA are idle high, and stops with exit code 3
  otherwise.
- It never reads without sending a command first: a read probe at the hardened configuration
  port can leave the port holding SCL low until power-off (FPGA-TN-02393 Section 6.5), and the
  FT2232H cannot follow clock stretching.
- Busy is polled with 0xF0; there are no fixed delays.
- The Feature Row and FEABITS read back correctly only in transparent mode (`74 08 00`), which is
  how `program` and `verify` read them; outside it they read `00000000ffffffff` / `ffff`.
- In the JEDEC file the Feature Row and FEABITS strings (`E` field) list bit 0 first: FEABITS
  `0000010001110000` is 0x0E20 on the device.
- `--dry-run` prints every transaction without hardware.

## Contents

| Type | Path | Content |
| :-- | :-- | :-- |
| RTL | [`src/rtl/i2c_cfg_core.sv`](src/rtl/i2c_cfg_core.sv) | Oscillator, power-on reset, bridge, adapter, EFB, REFRESH lockout, LEDs |
| RTL | [`src/rtl/i2c_cfg_golden.sv`](src/rtl/i2c_cfg_golden.sv), [`i2c_cfg_primary_a.sv`](src/rtl/i2c_cfg_primary_a.sv), [`i2c_cfg_primary_b.sv`](src/rtl/i2c_cfg_primary_b.sv) | Top level of each image |
| RTL | [`src/rtl/I2C2WB_bridge.v`](src/rtl/I2C2WB_bridge.v) | FPGA-RD-02190 bridge; only change: the four simulation-only `#100` delays removed |
| RTL | [`src/rtl/wb_one_access.sv`](src/rtl/wb_one_access.sv) | One EFB access per bridge strobe, read data hold, error flag |
| IP | [`src/ip/efb_cfg/`](src/ip/efb_cfg/) | `lscc_efb` 1.3.0, WISHBONE configuration interface, 26.6 MHz ([`efb_cfg.cfg`](src/ip/efb_cfg/efb_cfg.cfg)) |
| Constraint | [`src/cst/golden.pdc`](src/cst/golden.pdc), [`primary_a.pdc`](src/cst/primary_a.pdc), [`primary_b.pdc`](src/cst/primary_b.pdc) | sysCONFIG, USERCODE, pins (identical except USERCODE) |
| Constraint | [`src/cst/i2c_cfg.sdc`](src/cst/i2c_cfg.sdc) | Oscillator clock, false paths for the asynchronous I/O |
| Testbench | [`src/tb/tb_i2c_cfg.sv`](src/tb/tb_i2c_cfg.sv) | Self-checking testbench (host sequence at 100 and 400 kHz) |
| Testbench | [`src/tb/cfg_wb_model.sv`](src/tb/cfg_wb_model.sv) | Behavioural model of the EFB configuration interface |
| Testbench | [`src/tb/tb_efb_ack.sv`](src/tb/tb_efb_ack.sv) | Bridge WISHBONE timing through `wb_one_access`: Lattice EFB model, slaves with acknowledge delay 1..3, negative control |
| Implementation | [`lscc/i2c_cfg.rdf`](lscc/i2c_cfg.rdf), [`lscc/i2c_cfg1.sty`](lscc/i2c_cfg1.sty) | Radiant project with three implementations, strategy |
| Simulation | [`sim/rtl_filelist.f`](sim/rtl_filelist.f), [`sim/efb_ack_filelist.f`](sim/efb_ack_filelist.f) | Questa file lists |
| Script | [`scripts/create_project.tcl`](scripts/create_project.tcl) | Creates the Radiant project |
| Script | [`scripts/build.tcl`](scripts/build.tcl) | Builds all images (JEDEC and bitstream) |
| Script | [`scripts/xo4_cfg_i2c.py`](scripts/xo4_cfg_i2c.py) | Host programming tool (FT2232H channel B) |
| Script | [`scripts/bus_connectivity.py`](scripts/bus_connectivity.py) | I2C bus check with JTAG SAMPLE (FTDI pulls SCL0/SDA0 low, B12/A12/K1/K2 sampled) |
| Script | [`scripts/ftdi_pin_map.py`](scripts/ftdi_pin_map.py) | Diagnostic: which FTDI channel B pin reaches the bus |
| Script | [`scripts/xcf/run_xcf.tcl`](scripts/xcf/run_xcf.tcl) | Runs a Radiant Programmer chain file from `programmerc` |
| Script | [`scripts/xcf/t1_golden_spi.xcf`](scripts/xcf/t1_golden_spi.xcf) | Chain file: golden image into the SPI flash at 0x010000 (JTAG2SPI) |
| Script | [`scripts/xcf/t2_erase_flash.xcf`](scripts/xcf/t2_erase_flash.xcf) | Chain file: erase internal flash and Feature Row (blank device) |
| Script | [`scripts/xcf/t3_program_feature_row.xcf`](scripts/xcf/t3_program_feature_row.xcf), [`t3_read_feature_row.xcf`](scripts/xcf/t3_read_feature_row.xcf) | Chain files: program (or read) the Feature Row only |
| Log | [`logs/`](logs/) | Build, simulation and hardware test logs (`t<n>_*`) |
| Documentation | [`docs/design_plan.md`](docs/design_plan.md), [`docs/development_notes.md`](docs/development_notes.md) | Requirement, decisions and test plan; development and test record |
| Documentation | [`docs/i2c_cfg_setup.svg`](docs/i2c_cfg_setup.svg) | Block diagram of the test setup |
| Documentation | [`docs/`](docs/) | FPGA-EB-02073 v1.1, FPGA-DS-02125, FPGA-TN-02393, FPGA-TN-02403, FPGA-IPUG-02287, FPGA-TN-02391, BSDL FPGA-MD-02108 |

## Ports and pins

| Port | Ball | Direction | Function |
| :-- | :-- | :-- | :-- |
| `scl` | B12 | in, `PULLMODE=UP` | I2C clock (board SCL0) |
| `sda` | A12 | bidirectional, open drain, `PULLMODE=UP` | I2C data (board SDA0) |
| `led_n[7:0]` | G4, G3, J1, H1, F4, J2, H2, G1 | out | XLED7..XLED0, active low |

All pins LVCMOS33 (banks 0 and 5 at 3.3 V). Parameters of `i2c_cfg_core`: `I2C_ADDR` (7'h40),
`LED_PATTERN`, `OSC_FREQ` ("26.60"), `HEARTBEAT_BIT` (24), `REFRESH_LOCK_BIT` (23; the
testbench uses 14).

sysCONFIG (all images): `CONFIGURATION=CFG`, `MASTER_SPI_PORT=ENABLE`, `DUALBOOTGOLDEN=EXTERNAL`,
`I2C_PORT=DISABLE`, `JTAG_PORT=ENABLE`, `SLAVE_SPI_PORT=DISABLE`; `SDM_PORT` stays at its default
`DISABLE`.

## Reproducing the results

### Build and simulation

1. **EFB IP** (only if it must be regenerated): IP Catalog, `lscc_efb` 1.3.0, instance `efb_cfg`
   in `src/ip/efb_cfg`, WISHBONE interface, WISHBONE clock 26.6 MHz; primary I2C, secondary I2C,
   SPI, timer/counter, PLL and UFM all off (settings in
   [`efb_cfg.cfg`](src/ip/efb_cfg/efb_cfg.cfg)).
2. **Project** (only if `lscc/i2c_cfg.rdf` is missing): `<radiant>/bin/lin64/radiantc scripts/create_project.tcl`.
3. **Build:** `<radiant>/bin/lin64/radiantc scripts/build.tcl`.
   - Pass: each implementation reports `Timing score<setup> = 0.000` and `<hold> = 0.000`
     (`PAR_SUMMARY`), and its `.twr` shows no unconstrained paths.
   - The bitgen preference table shows `DUALBOOTGOLDEN EXTERNAL`, `MASTER_SPI_PORT ENABLE`,
     `I2C_PORT DISABLE`.
   - Outputs: `lscc/<impl>/i2c_cfg_<impl>.jed` and `.bit`.
4. **Simulation** (Questa with the Radiant `lfmxo4` library):
   - `qrun -sv -f sim/rtl_filelist.f -top tb_i2c_cfg` (adjust the OSCH model path in the file list
     to `<radiant>`). Pass: `TEST PASSED`, including the testbench messages `T5 address NACKed,
     no access during lockout (ok)` and `T5 IDCODE after lockout = 712be043 (ok)`.
   - `qrun -sv -f sim/efb_ack_filelist.f -top tb_efb_ack -reflib <radiant>/cae_library/simulation/libs/lfmxo4`.
     Pass: `TEST PASSED`.
   - **Known tool issue (design check for future software releases):** the MachXO4 EFB simulation
     model may not return the correct device ID; it was ported incorrectly from the MachXO3 EFB
     model. Radiant 2026.1.1 returns 0x012B2043 instead of 0x712BE043, so `tb_efb_ack` compares the
     two WISHBONE timings rather than the value. A fix is scheduled for a Radiant release not yet
     known: with each new release, re-run `tb_efb_ack` and, once the model returns 0x712BE043,
     make the testbench require that value.

### Board

Chain files: set every `<File>` element to the path of the image in your copy and `<PortAdd>` to the cable
port the Programmer detects (`FTUSB-<n>`), then run them from the Programmer GUI or with
`<programmer>/bin/lin64/programmerc scripts/xcf/run_xcf.tcl <chain file> FTUSB-<n>`. Pass for each:
`Operation: successful.` Host tool: `python3 scripts/xo4_cfg_i2c.py --url <url> <command>`.

5. **Golden image** (T1, JP8 fitted): [`t1_golden_spi.xcf`](scripts/xcf/t1_golden_spi.xcf) programs
   `lscc/golden/i2c_cfg_golden.bit` into the W25Q64JV at 0x010000 (erase, program, verify).
6. **Blank device** (T2): [`t2_erase_flash.xcf`](scripts/xcf/t2_erase_flash.xcf) ("Erase Only":
   internal flash and Feature Row), then power-cycle the board. Pass: `lines` reports
   `SCL=1 SDA=1/1` and `idcode` reports `IDCODE 0x712BE043` through the hardened port.
7. **Primary image through the hardened port** (T3): `program --jed
   lscc/primary_a/i2c_cfg_primary_a.jed --verify`. Pass: `verify: 2248 pages, 0 different`,
   status `DONE=1`, `fail=0`.
8. **Feature Row** (T3): [`t3_program_feature_row.xcf`](scripts/xcf/t3_program_feature_row.xcf).
   When the Programmer leaves programming mode the device boots `primary_a`. Pass: `usercode`
   reports `PRMA`, and `verify --jed lscc/primary_a/i2c_cfg_primary_a.jed` reports Feature Row
   `same` and `0 different` (exit code 0). `refresh` reports `PRMA` again.
9. **Update through the soft target** (T4): `program --jed lscc/primary_b/i2c_cfg_primary_b.jed
   --verify`, then `refresh`. Pass: `after refresh: USERCODE 0x50524D42 'PRMB'`.
10. **Fallback** (T5): `erase`, then `refresh`. Pass: `after refresh: USERCODE 0x474C4431 'GLD1'`,
    and `status` shows `primary_fail=1`.
11. **Recovery from the golden image** (T6): as step 9 with `primary_a`. Pass: `PRMA`, `status`
    shows `SDM_EN=1`, `primary_fail=0`.
12. **Interrupted update** (T7): `program --jed lscc/primary_b/i2c_cfg_primary_b.jed --stop-after
    1000`, then `refresh`. Pass: `GLD1`. Repeat step 11 to return to the primary image.

## Running on the board

- JP10 must be installed to connect FT2232H channel B to the I2C bus; LED D57 is then on.
- JP8 (flash chip select) must be installed for the golden image.
- The FT2232H has no serial number: address it by USB bus and address
  (`ftdi://ftdi:2232:<bus>:<addr>/1` for JTAG, `/2` for I2C) and look the address up again after
  a re-plug or power cycle.
- `scripts/bus_connectivity.py --jtag <url>/1 --i2c <url>/2` checks the I2C path without
  disturbing the running design (BSDL [FPGA-MD-02108](docs/FPGA-MD-02108-1-0-LFMXO4_110HC_CABGA484.bsm)).
- If `lines` reports SCL held low, the hardened port is stretching the clock: power-cycle the
  board.
- JTAG stays enabled in every image (`JTAG_PORT=ENABLE`) as the last-resort recovery path.

## References

- FPGA-RD-02190, I2C to WISHBONE Configuration Interface Bridge Usage Guide (Lattice).
- [FPGA-DS-02125](docs/FPGA-DS-02125-1-0-MachXO4-Family-Data-Sheet.pdf), MachXO4 Family Data Sheet.
- [FPGA-MD-02108](docs/FPGA-MD-02108-1-0-LFMXO4_110HC_CABGA484.bsm), LFMXO4-110 BSDL model
  (CABGA484, HC).
- [FPGA-TN-02393](docs/FPGA-TN-02393-1-3-MachXO4-Programming-and-Configuration-User-Guide.pdf),
  MachXO4 Programming and Configuration User Guide.
- [FPGA-TN-02403](docs/FPGA-TN-02403-1-1-MachXO4-Hardened-Control-Functions-User-Guide.pdf),
  MachXO4 Hardened Control Functions User Guide.
- [FPGA-IPUG-02287](docs/FPGA-IPUG-02287-1-1-MachXO4-EFB-Module-IP-User-Guide.pdf),
  MachXO4 EFB Module IP User Guide.
- [FPGA-TN-02391](docs/FPGA-TN-02391-1-1-MachXO4-sysCLOCK-PLL-Design-User-Guide.pdf),
  MachXO4 sysCLOCK PLL Design User Guide.
- [FPGA-EB-02073](docs/FPGA-EB-02073-1-1-MachXO4-Development-Board-User-Guide.pdf),
  MachXO4 Development Board User Guide.
