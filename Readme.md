# I2C_Config: I2C configuration updates with a dual-boot golden image (MachXO3LF)

| Item | Value |
| :-- | :-- |
| Device | LCMXO3LF-9400C-6BG484C (MachXO3LF) |
| Board | MachXO3-9400 Development Board (FPGA-EB-02004) |
| Software | Lattice Diamond 3.14 (Synplify Pro), Questa (RTL simulation) |
| HDL | SystemVerilog (new code), Verilog-2001 (bridge from FPGA-RD-02190) |
| IP | EFB (WISHBONE configuration interface only), generated with IPexpress/scuba |
| Based on | FPGA-RD-02190, I2C to WISHBONE Configuration Interface Bridge |

Notes:
- **Two images, one update method.**
  - A golden (fail-safe) image is stored in the external SPI flash.
  - The primary image is stored in the internal configuration flash.
  - On a blank device, the primary image is programmed through the hardened I2C configuration
    port.
  - Once running, every image provides a soft I2C target on the same pins and at the same
    address (0x40). The target accepts the same configuration commands, so the primary image is
    updated in the same way, with the same host tool.
- **Status:** built and simulated. The hardware tests have not been run yet (see "Running on the
  board").
- How the design was developed and tested: [`docs/development_notes.md`](docs/development_notes.md).
  The requirement, the decisions and the test plan: [`docs/design_plan.md`](docs/design_plan.md).

## Releases (git tags)

No release has been tagged yet. Tags will be named `r<Diamond version>` (for example `r3.14`),
with a suffix `-<n>` for later releases on the same version. The tag message holds the details.

## How it works

```
host I2C master ---- SCL0/SDA0 ---- balls B12 (SCL) / A12 (SDA)
                                        |
        blank device (Feature Row erased): hardened I2C configuration port, address 0x40
        configured device: i2c_cfg_core
            I2C2WB_bridge (I2C target, 0x40) -> EFB WISHBONE configuration interface
            -> configuration logic (same commands as the hardened port)
```

- **Dual boot** (FPGA-TN-02055 Section 5.3):
  - Every image is built with `CONFIGURATION=CFG`, `MASTER_SPI_PORT=ENABLE` and
    `DUALBOOTGOLDEN=EXTERNAL`.
  - The device loads the primary image from internal flash. On a CRC error or a load time-out
    it loads the golden image from SPI flash address 0x010000.
- **Shared pins.**
  - B12/A12 are the dedicated I2C configuration pins. The images set `I2C_PORT=DISABLE`, so the
    pins become user I/O and the soft target uses them.
  - The hardened port therefore answers only while the Feature Row is erased (blank device).
- **Soft target.**
  - `I2C2WB_bridge.v` (FPGA-RD-02190) turns I2C transactions into WISHBONE cycles on the EFB
    configuration registers:
    - an address match after START opens a command frame (CFGCR 0x70 = 0x80);
    - written bytes go to CFGTXDR 0x71 and read bytes come from CFGRXDR 0x73;
    - STOP closes the frame;
    - a repeated START keeps the frame open, which gives the hardened port's
      "command, repeated START, read" format.
  - Clock: the internal oscillator at 26.60 MHz. The bridge needs at least 16 times the SCL
    rate.
- **Known differences from the hardened port** (approved):
  - 7-bit addressing only, and no configuration-logic reset address 0x43;
  - transparent-mode updates only (offline mode would stop the soft target itself);
  - the target may NACK the end of a REFRESH command, because the device reloads.
- **What a derived design must keep:**
  - identical SYSCONFIG settings in every image;
  - the soft target and EFB in the golden image (it is the recovery path);
  - no other use of the EFB WISHBONE configuration interface while an update runs.

### Images

| Implementation | Top | Stored in | USERCODE | LEDs |
| :-- | :-- | :-- | :-- | :-- |
| `golden` | `i2c_cfg_golden` | SPI flash at 0x010000 (`.bit`) | `GLD1` | D1 to D7 on |
| `primary_a` | `i2c_cfg_primary_a` | internal configuration flash (`.jed`) | `PRMA` | D1 on |
| `primary_b` | `i2c_cfg_primary_b` | internal configuration flash (`.jed`) | `PRMB` | D1, D2 on |

LED D8 blinks in every image. The host reads the USERCODE (command 0xC0) to see which image is
running.

### Host programming tool

[`scripts/xo3_cfg_i2c.py`](scripts/xo3_cfg_i2c.py) is the same program for both targets. It:
- programs the configuration flash from a JEDEC file in transparent mode;
- polls busy with 0xF0, with no fixed delays;
- verifies one page at a time (Set Address 0xB4, then Read 0x73 with a page count of 1);
- programs DONE last, then sends disable (0x26) and bypass (0xFF).

Single-page reads are used because multi-page reads return extra bytes on the hardened I2C port
but not on the WISHBONE interface (FPGA-TN-02055 Section 8.6). The Feature Row is read and
compared but never written over I2C; it is programmed once over JTAG.

## Contents

| Type | Path | Content |
| :-- | :-- | :-- |
| RTL | [`src/rtl/i2c_cfg_core.sv`](src/rtl/i2c_cfg_core.sv) | Oscillator, power-on reset, bridge, EFB, LEDs |
| RTL | [`src/rtl/i2c_cfg_golden.sv`](src/rtl/i2c_cfg_golden.sv), [`i2c_cfg_primary_a.sv`](src/rtl/i2c_cfg_primary_a.sv), [`i2c_cfg_primary_b.sv`](src/rtl/i2c_cfg_primary_b.sv) | Top level of each image |
| RTL | [`src/rtl/I2C2WB_bridge.v`](src/rtl/I2C2WB_bridge.v) | FPGA-RD-02190 bridge; only change: the four simulation-only `#100` delays removed |
| IP | [`src/ip/config_efb/`](src/ip/config_efb/) | EFB with the WISHBONE configuration interface, 26.6 MHz |
| Constraint | [`src/cst/`](src/cst/) | One `.lpf` per image (SYSCONFIG, USERCODE, pins, clock) |
| Testbench | [`src/tb/tb_i2c_cfg.sv`](src/tb/tb_i2c_cfg.sv) | Self-checking testbench (host sequence at 100 and 400 kHz) |
| Testbench | [`src/tb/cfg_wb_model.sv`](src/tb/cfg_wb_model.sv) | Behavioural model of the EFB configuration interface |
| Implementation | [`lscc/i2c_cfg.ldf`](lscc/i2c_cfg.ldf), [`lscc/i2c_cfg.sty`](lscc/i2c_cfg.sty) | Diamond project with three implementations, strategy |
| Script | [`scripts/build.tcl`](scripts/build.tcl) | Builds all images (JEDEC and bitstream) |
| Script | [`scripts/xo3_cfg_i2c.py`](scripts/xo3_cfg_i2c.py) | Host programming tool (FT2232H channel B) |
| Script | [`scripts/gen_efb.sh`](scripts/gen_efb.sh) | EFB generation command line |
| Log | [`logs/`](logs/) | Build and simulation logs |
| Documentation | [`docs/design_plan.md`](docs/design_plan.md), [`docs/development_notes.md`](docs/development_notes.md) | Plan and decisions; development and test record |
| Documentation | [`docs/`](docs/) | FPGA-EB-02004, FPGA-TN-02055, FPGA-TN-02064, MachXO3-9400 pinout |

## Ports and pins

| Port | Ball | Direction | Function |
| :-- | :-- | :-- | :-- |
| `scl` | B12 | in | I2C clock (board SCL0 through R35) |
| `sda` | A12 | bidirectional, open drain | I2C data (board SDA0 through R37) |
| `led_n[7:0]` | G4, G3, F1, E1, F4, E3, E2, D1 | out | LEDs D8..D1, active low |

Parameters of `i2c_cfg_core`: `I2C_ADDR` (7'h40), `LED_PATTERN`, `OSC_FREQ` ("26.60"),
`HEARTBEAT_BIT` (24).

## Reproducing the results

1. **EFB core** (only if it must be regenerated): IPexpress, module EFB, WISHBONE configuration
   interface only, WISHBONE clock 26.6 MHz. The equivalent command line is in
   [`scripts/gen_efb.sh`](scripts/gen_efb.sh) (`<diamond>/ispfpga/bin/lin64/scuba ...`).
2. **Build:** `<diamond>/bin/lin64/pnmainc scripts/build.tcl` (after sourcing `diamond_env`).
   - Pass: each implementation reports `Timing score: 0` in its `.twr`.
   - Outputs: `lscc/<impl>/i2c_cfg_<impl>.jed` and `.bit`.
3. **Simulation:** compile with Questa, in this order:
   - `<diamond>/cae_library/simulation/verilog/machxo3l/OSCH.v`;
   - `src/rtl/I2C2WB_bridge.v` and `src/rtl/*.sv`;
   - `src/tb/cfg_wb_model.sv` and `src/tb/tb_i2c_cfg.sv`;
   
   then run top `tb_i2c_cfg` to the end. Pass: `TEST PASSED`.
4. **Golden image:** Programmer, SPI flash S25FL116K (JTAG to SPI pass-through), program
   `lscc/golden/i2c_cfg_golden.bit` at address 0x010000.
5. **Primary image:** fit JP10, erase the device's internal flash including the Feature Row over
   JTAG (blank device), then program the configuration flash through the hardened port:
   `python3 scripts/xo3_cfg_i2c.py program --jed lscc/primary_a/i2c_cfg_primary_a.jed --verify`.
   Program the Feature Row of the same `.jed` over JTAG, then send `refresh` (soft target).
   Do not REFRESH before the Feature Row is written: the hardened port and the soft target would
   both answer at 0x40. See open item O1 in [`docs/design_plan.md`](docs/design_plan.md).
6. **Update through the soft target:** the same command with `primary_b`. Pass: `usercode` reports
   `PRMB`.

## Running on the board

- JP10 must be installed to connect FT2232H channel B to the I2C bus (FPGA-EB-02004 Table 6.1);
  LED D57 is then on.
- JTAG uses channel A. The test sequence is in [`docs/design_plan.md`](docs/design_plan.md),
  Section 5. Not run yet.

## References

- FPGA-RD-02190, I2C to WISHBONE Configuration Interface Bridge Usage Guide (Lattice).
- [FPGA-TN-02055](docs/FPGA-TN-02055-3-5-MachXO3-Programming-and-Configuration-User-Guide.pdf),
  MachXO3 Programming and Configuration User Guide.
- [FPGA-TN-02064](docs/FPGA-TN-02064-2-4-Using-Hardened-Control-Functions-in-MachXO3-Devices-Reference-Guide.pdf),
  Using Hardened Control Functions in MachXO3 Devices Reference Guide.
- [FPGA-EB-02004](docs/FPGA-EB-02004-1-2-MachXO3-9400-Development-Board-User-Guide.pdf),
  MachXO3-9400 Development Board User Guide.
- [MachXO3-9400 pinout](docs/MachXO3-9400-Pinout.csv).
