# I2C_Config: I2C configuration updates with a dual-boot golden image (MachXO4)

| Item | Value |
| :-- | :-- |
| Device | LFMXO4-110HC-5BBG484C (MachXO4) |
| Board | MachXO4 Development Board ([FPGA-EB-02073](docs/FPGA-EB-02073-1-1-MachXO4-Development-Board-User-Guide.pdf)) |
| Software | Lattice Radiant 2026.1.1 (Synplify Pro), Questa (RTL simulation), Radiant Programmer |
| HDL | SystemVerilog (new code), Verilog-2001 (bridge from FPGA-RD-02190) |
| IP | `lscc_efb` 1.3.0 (WISHBONE configuration interface only) |
| Based on | FPGA-RD-02190, I2C to WISHBONE Configuration Interface Bridge |

Notes:
- **Two images, one update method.**
  - A golden (fail-safe) image is stored in the external SPI flash at 0x010000.
  - The primary image is stored in the internal configuration flash.
  - On a blank device, the primary image is programmed through the hardened I2C configuration
    port.
  - Once running, every image provides a soft I2C target on the same pins and at the same
    address (0x40). It accepts the same configuration commands, so the primary image is updated
    in the same way, with the same host tool.
- **Status:** built (timing met, 100 % constraint coverage), simulated, and tested on the MachXO4
  Development Board: hardened-port programming of a blank device, updates through the soft
  target, REFRESH, and fallback to the golden image after an erased or interrupted update all
  passed (test plan T0 to T7).
- How the design was developed and tested: [`docs/development_notes.md`](docs/development_notes.md).
  The requirement, the decisions and the test plan: [`docs/design_plan.md`](docs/design_plan.md).

## Releases (git tags)

No release has been tagged yet on this branch. Tags will be named `r<Radiant version>` (for
example `r2026.1.1`), with a suffix `-<n>` for later releases on the same version.

## How it works

```
host I2C master ---- SCL0/SDA0 ---- balls B12 (SCL) / A12 (SDA)
                                        |
        blank device (Feature Row erased): hardened I2C configuration port, address 0x40
        configured device: i2c_cfg_core
            I2C2WB_bridge (I2C target, 0x40) -> EFB WISHBONE configuration registers
            -> configuration logic (same commands as the hardened port)
```

- **Dual boot** ([FPGA-TN-02393](docs/FPGA-TN-02393-1-3-MachXO4-Programming-and-Configuration-User-Guide.pdf) Section 6.3.1):
  - every image is built with `CONFIGURATION=CFG`, `MASTER_SPI_PORT=ENABLE` and
    `DUALBOOTGOLDEN=EXTERNAL`;
  - the device loads the primary image from internal flash; on a CRC error or a load time-out it
    loads the golden image from SPI flash address 0x010000.
- **Shared pins.**
  - B12/A12 are the dedicated I2C configuration pins. The images set `I2C_PORT=DISABLE`, so the
    pins become user I/O and the soft target uses them.
  - The hardened port therefore answers only while the Feature Row is erased (blank device).
- **Soft target.**
  - `I2C2WB_bridge.v` (FPGA-RD-02190) turns I2C transactions into WISHBONE cycles on the EFB
    configuration registers ([FPGA-IPUG-02287](docs/FPGA-IPUG-02287-1-1-MachXO4-EFB-Module-IP-User-Guide.pdf)):
    - an address match after START opens a command frame (0x70 = 0x80);
    - written bytes go to 0x71 and read bytes come from 0x73;
    - STOP closes the frame (0x70 = 0x00);
    - a repeated START keeps the frame open, which gives the hardened port's
      "command, repeated START, read" format.
  - The bridge holds each WISHBONE access for two clocks and does not wait for `ack`. The EFB
    acknowledges every configuration-register access on the second clock (checked with the
    Lattice EFB simulation model).
  - Clock: the internal oscillator OSCH at 26.60 MHz. The bridge needs at least 16 times the SCL
    rate.
- **Reload by REFRESH** (0x79 00 00), not by the PROGRAMN pin (`SDM_PORT=DISABLE`).
  - Any configuration access during tREFRESH aborts the refresh and leaves the device
    unprogrammed (FPGA-IPUG-02287 Table 6.15).
  - **REFRESH lockout:** when the core sees a command frame that starts with 0x79 being closed,
    it disables the soft target (`bridge_enable = 0`: it NACKs and makes no EFB access). The
    refresh then reconfigures the device; if it does not take place, the target comes back after
    2^`REFRESH_LOCK_BIT` clocks (about 315 ms).
  - The host keeps the bus idle after REFRESH: tREFRESH is 5.2 ms typical, 9.1 ms worst case from
    internal flash ([FPGA-DS-02125](docs/FPGA-DS-02125-1-0-MachXO4-Family-Data-Sheet.pdf)
    Table 3.25), and a fallback to the golden image in SPI flash adds about 0.15 s.
- **Known differences from the hardened port:**
  - 7-bit addressing only;
  - transparent-mode updates only (offline mode would stop the soft target itself);
  - the target may NACK the end of a REFRESH command, because the device reloads.
- **What a derived design must keep:**
  - identical sysCONFIG settings in every image;
  - the soft target and EFB in the golden image (it is the recovery path);
  - no other use of the EFB WISHBONE configuration interface while an update runs.

### Images

| Implementation | Top | Stored in | USERCODE | LEDs |
| :-- | :-- | :-- | :-- | :-- |
| `golden` | `i2c_cfg_golden` | SPI flash at 0x010000 (`.bit`) | `GLD1` (0x474C4431) | XLED0 to XLED6 on |
| `primary_a` | `i2c_cfg_primary_a` | internal configuration flash (`.jed`) | `PRMA` (0x50524D41) | XLED0 on |
| `primary_b` | `i2c_cfg_primary_b` | internal configuration flash (`.jed`) | `PRMB` (0x50524D42) | XLED0, XLED1 on |

XLED7 blinks in every image. The host reads the USERCODE (command 0xC0) to see which image is
running.

### Host programming tool

[`scripts/xo4_cfg_i2c.py`](scripts/xo4_cfg_i2c.py) (Python 3, pyftdi) is the same program for both
targets. It:
- programs the configuration flash from a JEDEC file in transparent mode;
- polls busy with 0xF0, with no fixed delays;
- verifies one page at a time (Set Address 0xB4, then Read 0x73 with a page count of 1);
- programs USERCODE and DONE last, then sends disable (0x26) and bypass (0xFF);
- after `refresh` (or `program --refresh`) keeps the bus idle for `--refresh-wait` ms (default
  300), then reads USERCODE to show which image runs.

It erases the configuration flash only (0x0E 04 00 00). The Feature Row is read and compared but
never written over I2C; it is programmed over JTAG with the Radiant Programmer. `--dry-run` prints
every transaction without hardware.

## Contents

| Type | Path | Content |
| :-- | :-- | :-- |
| RTL | [`src/rtl/i2c_cfg_core.sv`](src/rtl/i2c_cfg_core.sv) | Oscillator, power-on reset, bridge, EFB, LEDs |
| RTL | [`src/rtl/i2c_cfg_golden.sv`](src/rtl/i2c_cfg_golden.sv), [`i2c_cfg_primary_a.sv`](src/rtl/i2c_cfg_primary_a.sv), [`i2c_cfg_primary_b.sv`](src/rtl/i2c_cfg_primary_b.sv) | Top level of each image |
| RTL | [`src/rtl/I2C2WB_bridge.v`](src/rtl/I2C2WB_bridge.v) | FPGA-RD-02190 bridge; only change: the four simulation-only `#100` delays removed |
| IP | [`src/ip/efb_cfg/`](src/ip/efb_cfg/) | `lscc_efb` 1.3.0, WISHBONE configuration interface, 26.6 MHz ([`efb_cfg.cfg`](src/ip/efb_cfg/efb_cfg.cfg)) |
| Constraint | [`src/cst/golden.pdc`](src/cst/golden.pdc), [`primary_a.pdc`](src/cst/primary_a.pdc), [`primary_b.pdc`](src/cst/primary_b.pdc) | sysCONFIG, USERCODE, pins (identical except USERCODE) |
| Constraint | [`src/cst/i2c_cfg.sdc`](src/cst/i2c_cfg.sdc) | Oscillator clock, false paths for the asynchronous I/O |
| Testbench | [`src/tb/tb_i2c_cfg.sv`](src/tb/tb_i2c_cfg.sv) | Self-checking testbench (host sequence at 100 and 400 kHz) |
| Testbench | [`src/tb/cfg_wb_model.sv`](src/tb/cfg_wb_model.sv) | Behavioural model of the EFB configuration interface |
| Testbench | [`src/tb/tb_efb_ack.sv`](src/tb/tb_efb_ack.sv) | Lattice EFB model driven with the bridge's WISHBONE timing |
| Implementation | [`lscc/i2c_cfg.rdf`](lscc/i2c_cfg.rdf), [`lscc/i2c_cfg1.sty`](lscc/i2c_cfg1.sty) | Radiant project with three implementations, strategy |
| Simulation | [`sim/rtl_filelist.f`](sim/rtl_filelist.f), [`sim/efb_ack_filelist.f`](sim/efb_ack_filelist.f) | Questa file lists |
| Script | [`scripts/create_project.tcl`](scripts/create_project.tcl) | Creates the Radiant project |
| Script | [`scripts/build.tcl`](scripts/build.tcl) | Builds all images (JEDEC and bitstream) |
| Script | [`scripts/xo4_cfg_i2c.py`](scripts/xo4_cfg_i2c.py) | Host programming tool (FT2232H channel B) |
| Script | [`scripts/bus_connectivity.py`](scripts/bus_connectivity.py) | I2C bus check with JTAG SAMPLE (FTDI pulls SCL0/SDA0 low, B12/A12/K1/K2 sampled) |
| Script | [`scripts/ftdi_pin_map.py`](scripts/ftdi_pin_map.py) | Diagnostic: which FTDI channel B pin reaches the bus |
| Log | [`logs/`](logs/) | Build and simulation logs |
| Documentation | [`docs/design_plan.md`](docs/design_plan.md), [`docs/development_notes.md`](docs/development_notes.md) | Plan and decisions; development and test record |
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

## Reproducing the results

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
     to `<radiant>`). Pass: `TEST PASSED`, including `T5 address NACKed, no access during
     lockout (ok)`.
   - `qrun -sv -f sim/efb_ack_filelist.f -top tb_efb_ack -reflib <radiant>/cae_library/simulation/libs/lfmxo4`.
     Pass: `TEST PASSED`.
   - **Known tool issue (design check for future software releases):** the MachXO4 EFB simulation
     model may not return the correct device ID; it was ported incorrectly from the MachXO3 model.
     Radiant 2026.1.1 returns 0x012B2043 instead of 0x712BE043, so `tb_efb_ack` compares the two
     WISHBONE timings rather than the value. A fix is scheduled for a Radiant release not yet
     known: with each new release, re-run `tb_efb_ack` and, once the model returns 0x712BE043,
     make the testbench require that value.
5. **Golden image:** Radiant Programmer, external SPI flash through JTAG (JTAG2SPI), program
   `lscc/golden/i2c_cfg_golden.bit` at 0x010000. JP8 (flash chip select) must be fitted.
6. **Primary image on a blank device:** `python3 scripts/xo4_cfg_i2c.py --url <ftdi-url> program
   --jed lscc/primary_a/i2c_cfg_primary_a.jed --verify`, then program the Feature Row over JTAG
   from the same JEDEC file and run `refresh`. Pass: the tool reports `after refresh: USERCODE
   0x50524D41 'PRMA'`.
7. **Update through the soft target:** `program --jed lscc/primary_b/i2c_cfg_primary_b.jed
   --verify --refresh`. Pass: `after refresh: USERCODE 0x50524D42 'PRMB'`.

## Running on the board

- JP10 must be installed to connect FT2232H channel B to the I2C bus; LED D57 is then on.
  The FT2232H on this board has no serial number: address it by USB bus and address.
- JP8 (flash chip select) must be installed for the golden image.
- `scripts/bus_connectivity.py --jtag <url>/1 --i2c <url>/2` checks the I2C path without
  disturbing the running design (BSDL [FPGA-MD-02108](docs/FPGA-MD-02108-1-0-LFMXO4_110HC_CABGA484.bsm)).
- JTAG uses channel A. The test sequence (T0 to T7) is in
  [`docs/design_plan.md`](docs/design_plan.md), Section 5; results in
  [`docs/development_notes.md`](docs/development_notes.md).
- The host tool never reads without first sending a command, and probes addresses with writes
  only: a read probe at the hardened configuration port of a blank device can leave it holding
  SCL low until power-off (FPGA-TN-02393 Section 6.5).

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
