# Development notes: I2C_Config

> This document records how the design was developed and tested and may contain references to
> the internal development environment (the build host `lb`, `/mnt/lscc` and `/mnt/tools`
> paths, the `lattice-prompt` MCP server, board serial numbers). These are not needed to use or
> rebuild the design.

Requirement, decisions and test plan: [design_plan.md](design_plan.md).

## 1. Sources and changes

- The reference design FPGA-RD-02190 is kept outside the repository, in
  `FPGA-RD-02190-I2C-WISHBONE-Configuration-Interface-Bridge/` (ignored by git).
- `src/rtl/I2C2WB_bridge.v` is the reference file with one change: `wb_str <= #100 1;` became
  `wb_str <= 1;` in four places.
  - Synthesis ignores these delays.
  - In simulation, at the 26.6 MHz clock (37.6 ns period), the delayed set landed after the
    sequencer had already cleared the strobe and left it stuck high.
  - The reference testbench ran the WISHBONE clock at 3.2 MHz, where 100 ns was shorter than one
    period.
- The reference top level (`I2C2WB_bridge_sysconfig.v`), with its external clock, reset and
  enable pins, is replaced by `i2c_cfg_core.sv`:
  - OSCH internal oscillator;
  - power-on reset counter;
  - enable tied high;
  - `I2C_ADDR` 0x40 instead of the reference top's 0x42.
- EFB: regenerated with the reference's scuba command line and `-freq 26.6`
  ([`scripts/gen_efb.sh`](../scripts/gen_efb.sh)). The only difference from the reference core is
  `EFB_WB_CLK_FREQ = "26.6"` instead of `"50.0"`.
- Synthesis uses Synplify Pro, because Diamond LSE does not support SystemVerilog (Diamond help,
  "About Lattice Synthesis Engine").
- The strategy file [`lscc/i2c_cfg.sty`](../lscc/i2c_cfg.sty) is copied from the reference design.
  - An empty strategy file stopped the flow in PAR at thermal analysis: "Clock frequency cannot
    be 0. Please set Default Clock Frequency in thermal analysis of Strategy".
  - The reference file sets `PROP_THERMAL_DefaultFreq=100`.

## 2. Build (Diamond 3.14, 2026-12-07)

- Route: by hand on `lb` ([`scripts/run_diamond_lb.sh`](../scripts/run_diamond_lb.sh)), because
  Diamond has no MCP tool. It uses `diamond_env`, `LM_LICENSE_FILE` and `LD_PRELOAD` of the system
  `libstdc++`. Log: [logs/diamond_build.log](../logs/diamond_build.log), `EXIT=0`.

| Image | LUT4 | Registers | SLICEs | Worst setup / hold slack (ns) | Coverage | Timing score |
| :-- | --: | --: | --: | :-- | :-- | :-- |
| `primary_a` | 128 | 109 | 67 | 30.281 / 0.306 | 98.98 % | 0 / 0 |
| `primary_b` | 128 | 109 | 67 | 30.281 / 0.306 | 98.98 % | 0 / 0 |
| `golden` | 127 | 109 | 67 | 30.374 / 0.306 | 98.98 % | 0 / 0 |

- Clock: `FREQUENCY NET "u_core/clk" 26.6 MHz`. The `.twr` reports it as `u_core.clk`, with 1109
  items scored.
- Checked in the reports:
  - Bitgen report (`.bgn`): `I2C_PORT=DISABLE`, `MASTER_SPI_PORT=ENABLE`, `DUALBOOTGOLDEN=EXTERNAL`,
    `CONFIGURATION=CFG`, `SDM_PORT=PROGRAMN`, `JTAG_PORT=ENABLE`, `COMPRESS_CONFIG=ON` (default).
  - Pad report: `scl` B12 (PT27C, input, pull-up), `sda` A12 (PT27D, bidirectional, pull-up),
    LEDs as constrained.
  - JEDEC files: `UAPRMA`, `UAPRMB`, `UAGLD1`.
  - Feature Row: 64 zero bits, FEABITS `0000000001110000`.
  - CFG rows: 2209 for the primary images (393 non-zero) and 2212 for the golden image.
  - UFM rows: all zero.
- Reviewed warning: `map: Using local reset signal 'u_core.un3_rst_i' to infer global GSR`, in
  every image. This is intended: the power-on reset drives GSR.

## 3. RTL simulation (2026-12-07)

- MCP call (`lattice-prompt`, Questa OEM on `lb`):
  `simulate_rtl_detached(work_dir=<p>/sim, sim_dir=<p>/sim/rtl, device=lfmxo4,
  sim_filelist=<p>/sim/rtl_filelist.f, top=tb_i2c_cfg, skip_validate=true, clean=true)`, then
  `simulate_rtl_wait`.
  - `device=lfmxo4` is a stand-in: the server accepts only Radiant devices. The design needs only
    the Diamond OSCH model, which is listed in the file list.
  - `skip_validate=true`: the server's plan and review gate is for Propel/Radiant projects. The
    plan for this design is [design_plan.md](design_plan.md).
- The EFB is replaced by [`src/tb/cfg_wb_model.sv`](../src/tb/cfg_wb_model.sv). The Diamond EFB
  simulation model is encrypted, and the testbench needs to inspect each WISHBONE frame.
- Result ([logs/sim_rtl.log](../logs/sim_rtl.log)): `TEST PASSED`, 0 errors, 0 warnings.
  - At 100 kHz and 400 kHz: IDCODE 0x612BE043; address 0x41 ignored (no ACK, no frame); USERCODE;
    enable, CFG erase, 4 pages, USERCODE, single-page read-back of 4 pages, Feature Row and FEABITS
    read, DONE, status, disable, bypass, REFRESH.
  - 94 WISHBONE frames. Every frame matched the bytes sent.
  - 28 polls returned busy, so the polling path ran.
  - A repeated START did not open a second frame.
  - The target never pulled SDA low while not addressed.
- Limits: the model is behavioural. The real configuration interface's busy times, page-read
  behaviour and response to commands are confirmed only on hardware (H3, H5).

## 4. Host tool

- [`scripts/xo3_cfg_i2c.py`](../scripts/xo3_cfg_i2c.py) runs on `lb`, where pyftdi is installed.
  Default URL `ftdi://ftdi:2232/2`, overridable with `XO3_I2C_URL`. On this board:
  `ftdi://ftdi:2232:FT_XO33CYK16/2`.
- Byte order of page data: each 128-bit JEDEC row is sent as 16 bytes, left-most character first
  as the MSB.
  - Confirmed against the Lattice Deployment Tool I2C data file of the board's Raspberry Pi demo
    (`/mnt/lscc/devel/Boards/MachXO3/MachXO3_Dev_Board/MachXO3_DevBrd_Raspi_I2C_Expander/raspi/ispvm_embedded/i2c_embedded/raspi_i2c_embedded_program.ied`).
  - Its first rows appear in that file in this order. The bit-reversed order does not match.
- The same demo's algorithm file (`.iea`) reads the Feature Row (0xE7) and FEABITS (0xFB) but
  never writes them. It erases CFG and UFM (`0E 0C 00 00`). See design plan open item O1.
- 2026-12-09, O1 option (b): the `--write-feature-row` option was removed. `program` always erases
  CFG only (`0E 04 00 00`) and only reports a Feature Row mismatch. Dry run of `primary_b`: erase
  operand `0x040000`, no `0xE4`/`0xF8`. The JEDEC files carry a Feature Row of 64 zero bits and
  FEABITS `0x0070`.
- Dry run (`--dry-run program --jed lscc/primary_b/... --verify --refresh`): 8852 transactions,
  in the expected order.

## 5. Board facts used

Board: MachXO3-9400 Development Board (FPGA-EB-02004 rev 1.2). Facts also recorded in
`rd1046_xo3l_validation/docs/development_notes.md`, Section 5.

- FT2232H serial `FT_XO33CYK16`: channel A is JTAG (`FTUSB-0`), channel B is I2C (`FTUSB-1`).
  - FTDI_SCL is BCBUS0 and FTDI_SDA is BCBUS2, reaching SCL0/SDA0 only with JP10 installed.
  - JP10 was not installed on 2026-12-07; installed by 2026-12-09 (user).
- B12/A12 (PT27C_SCL/PT27D_SDA) are on SCL0/SDA0 through R35/R37 (fitted). K1/K2 and the L-ASC10
  are on the same bus through R98/R97 (fitted).
- LEDs D1..D8 are on balls D1, E2, E3, F4, E1, F1, G3, G4 (bank 5, 3.3 V) and light when driven
  low (Table 7.3).
- SPI flash U6: Cypress S25FL116K0XMFI04, 16 Mbit, chip select CSSPIN (AA3).
  - JP8 (labelled "Flash CS" on the board) connects CSSPIN to the U6 CS#. It was NOT fitted on
    2026-12-09 (user), so the flash cannot be selected. It must be fitted for SPI flash programming
    and for the golden image to boot (dual boot).

## 6. Open items

See [design_plan.md](design_plan.md), Section 6 (O1, closed: Feature Row over JTAG), and the hardware tests H0 to H6.

## 7. Hardware test H0 (2026-12-09)

- IDCODE (read-only, `radiant_device_detect`): `FTUSB-0` (FT2232H `FT_XO33CYK16`, channel A) reads
  `0x612BE043`, LCMXO3LF-9400C.
- SPI flash programming with the Radiant Programmer 2026.1.1 (`programmerc`,
  `scripts/xcf/run_xcf.tcl`, chain file `scripts/xcf/golden_spi_ftusb0.xcf`, adapted from a
  Diamond 3.12 MachXO3LF-9400C + S25FL116K chain file). Output: `logs/h0_program.log`.
  - Radiant needs `<Comm>JTAG2SPI</Comm>`, memory type `External SPI Flash Memory (SPI FLASH)`,
    operation `Erase,Program,Verify`, access mode `Direct Programming`. The FPGA loader operation
    `Enable SPI` is defined only under memory type `Static Random Access Memory (SRAM)`, access
    mode `Direct Programming` (`XO3LF.svp` action 117: shadow Feature Row MSPI enable, then SRAM
    erase).
  - Result: `Enable SPI` completed ("Operation Done. No errors."), then the flash ID check failed
    (`Received TDO(000000000)`, expected `0x15` in bits 32..25: "Failed to read the device's ID ...
    TCK Divider Setting value to 3 or more"). Nothing in the SPI flash or the internal flash was
    erased or written. The FPGA SRAM was erased by `Enable SPI`.
- Retry at TCK divider 10 (2.73 MHz, `<TCKDelay>10</TCKDelay>`, `logs/h0_program_tck10.log`): the
  same result (`Received TDO(000000000)`). The first run was already at divider 5 (5 MHz). TCK
  speed is therefore unlikely to be the cause: the flash does not answer at all (SPISO low).
- Board facts to check (FPGA-EB-02004 schematic): U6 is reached through R72 (SISPI-SDI), R73
  (SDO-SPISO) and R74 (MCLK-SCK), with CSSPIN (AA3) on CS#; a jumper JP8 appears next to the U6
  WP#/CS# nets and its role is not described in the guide text. FPGA-TN-02055 Section 5.2 requires
  a 1 kOhm pull-up on MCLK for JTAG to MSPI pass-through.
- Cause (2026-12-09): JP8 ("Flash CS") is not fitted (user), so CSSPIN does not reach the flash
  CS# and the flash never answers. This explains the all-zero ID at both TCK speeds.
- Run with JP8 fitted (2026-12-09 19:25, 2.73 MHz, `logs/h0_program_jp8.log`): `Enable SPI` and
  the flash ID check passed; the run then stayed in "Erasing..." until the 600 s limit stopped
  `programmerc` (19:35:08). Nothing was verified.
- Cause found in the flash algorithm (`programmer/data/vmdata/database/flash/M45PE80_Algo_JTAG2SPI.svp`,
  `FUNCTION ERASE`, used for the S25FL116K): the sector count is
  `(END_ADDRESS/65536 + 1, but 2 is replaced by 1) - START_ADDRESS/65536`. For a single sector at
  0x010000 (end 0x010000 or 0x01FFFF) this gives `1 - 1 = 0`, and `REPEAT 0` is the algorithm's
  "repeat over the data" form, so the loop of 1 s sector erases did not end as intended. The
  replacement of 2 by 1 only suits a single sector at address 0. The SPI flash contents after this
  run are unknown (sectors may have been erased); the internal flash was not touched.
- Fix: `EndAddress` 0x0002FFFF gives `3 - 1 = 2` sectors (0x010000 and 0x020000; the image is
  35728 bytes, sector 0x020000 is unused).
- Result (2026-12-09 19:44, `logs/h0_program_end2.log`): `Enable SPI` done, flash ID checked,
  erase (2 sectors), program and verify of `lscc/golden/i2c_cfg_golden.bit` at 0x010000:
  "Operation Done. No Error", "Operation: successful", 7 s in total at 2.73 MHz; `pgr_program run`
  returned 0. H0 passed. The golden image boots only when the internal flash fails (H4, H6).

## 8. Hardware test H1 (2026-12-10)

- Chain files `scripts/xcf/h1_*.xcf` (FTUSB-0, TCK divider 10). Operation names from
  `XO3LF.svp`: FLASH / Direct Programming has `Erase Only`; memory type `Advanced Security Keys
  Programming`, access mode `Feature Rows Programming` has `Read Feature Row`, `Erase Feature Row`,
  `Program Feature Row`, `Update Feature Row`, `Verify Feature Row`.
- `Read Feature Row` (read-only, `logs/h1_read_feature_row_before.log`): successful, but the values
  are not printed; the programmer wrote only IDCODE and status to `/tmp/LCMXO3LF-9400C0.bjd` on `lb`.
- Step 1, `Erase Only` (`logs/h1_erase_flash.log`): successful, 7 s ("Number of Loop = 519/4500").
- Step 2, `Erase Feature Row` (`logs/h1_erase_feature_row.log`): rejected at the setup check, nothing
  done: "Failed to read the Security setup structure. The structure can be setup in Device
  Information Dialog." The Feature Row operations need extra chain-file content (to be found
  before H2, which needs `Program Feature Row`).
- Step 3: board power-cycled by the user after step 1.
- Step 4, read-only I2C checks through FT2232H channel B (`logs/h1_i2c_checks.log`): `scan` found no
  acknowledge at any address 0x08..0x77; `idcode`, `usercode`, `status` and `featurerow` NACKed at
  the address byte (reads `ff`). The L-ASC10 (U7) is on the same global bus and should answer too,
  so the FTDI to SCL0/SDA0 path is the first suspect, as in `rd1046_xo3l_validation` (development
  notes there, lines 123..151): the FSA4157 muxes U10/U11 select the FTDI only when JP10 is fitted
  (USB_I2C_EN = 1, red LED D57 on; FPGA-EB-02004 Section 6.1, Table 6.1). Note: J10 on this board
  is an unfitted oscillator footprint (FPGA-EB-02004 Table 4.x, OSC_IN), not the I2C jumper.
- USB check (user request): the board's FT2232H, serial `FT_XO33CYK16`, is at USB path 3-1.3 on
  `lb` (bus 3, device 30); the tool opened `ftdi://ftdi:2232:FT_XO33CYK16/2` (channel B).
- **Host tool wiring error found and fixed.** FPGA-EB-02004 Figure A.3 (zoomed): BCBUS0..7 are
  not connected (X). FTDI_SCL is BDBUS0 (R23); FTDI_SDA is BDBUS1 (R24) and BDBUS2 (R25), the
  standard MPSSE I2C wiring. The tool (and `rd1046_xo3l_validation/scripts/xo3_i2c.py`, its
  source, whose notes also say BCBUS0/BCBUS2) bit-banged BCBUS0/BCBUS2. The transport is now
  pyftdi's `I2cController` on interface 2 (class `FtdiI2c`). Re-run of the checks
  (`logs/h1_i2c_checks_2.log`): still no acknowledge at any address.
- Idle levels, all channel B pins inputs (read-only): BDBUS7..0 = `11111100`, BCBUS = `11111111`.
  SCL (BDBUS0) and BDBUS1 read **low**; BDBUS2 reads high although R24 and R25 both go to
  FTDI_SDA in the schematic.
- Likely cause: **no pull-ups on SCL0/SDA0 while the FPGA is blank.** FPGA-TN-02055: outside User
  Mode the I/Os are high-Z with weak pull-down (lines 472, 543 of the text), and SCL/SDA need an
  external pull-up (Section on the I2C port). The board guide lists no discrete pull-up on
  SCL0/SDA0; with a design loaded the FPGA's own pull-ups (`PULLMODE=UP` on B12/A12) held the bus
  high (`rd1046` JTAG SAMPLE: all high). Second point: BDBUS2 does not follow BDBUS1, so one of
  R24/R25 may be open; pyftdi reads SDA on BDBUS2.

## 9. Hardware test H2 (2026-12-10)

- `scripts/xcf/h2_program_primary_a_ftusb0.xcf`, FLASH / Direct Programming / `Erase,Program,Verify`
  of `lscc/primary_a/i2c_cfg_primary_a.jed` (`logs/h2_program_primary_a.log`): successful, 55 s,
  ends with "Verify SRAM DONE Bit" (the device reloaded and runs the image).
- JTAG check (`scripts/bus_connectivity.py`, adapted from rd1046 for BDBUS, read-only SAMPLE plus
  FTDI open-drain lows; `logs/h2_bus_connectivity.log`): IDCODE 0x612BE043, **USERCODE
  0x50524D41 (`PRMA`)**. The FPGA sees B12, A12, K1, K2 high (the image's pull-ups work).
- I2C through the soft target (`logs/h2_i2c_checks.log`): no acknowledge at any address.
- The FTDI side is not connected to the bus: holding BDBUS0 or BDBUS1 low changes nothing at
  B12/A12/K1/K2. BDBUS0 and BDBUS1 read low and BDBUS2 reads high in every state, while the bus
  at the FPGA is high. Open: where the FTDI_SCL/FTDI_SDA path is broken (R23..R25, TP1/TP2, the
  FSA4157 U10/U11 B1 side, USB_I2C_EN) or whether this board's FT2232H channel B uses other pins.
- TP1 (FTDI_SCL) and TP2 (FTDI_SDA) measure about 3.3 V (user): the FSA4157 muxes connect them to
  the pulled-up bus.
- Pin map (`scripts/ftdi_pin_map.py`, `logs/h2_ftdi_pin_map.log`): each of BDBUS0..7 and
  BCBUS0..7 held low for 20 ms while JTAG SAMPLE reads B12/A12/K1/K2. Every pin reads back its own
  low (the FTDI drives), but **no pin pulls any bus ball low**. BDBUS0/BDBUS1 read low even when
  released, although TP1/TP2 are at 3.3 V. Conclusion: no FT2232H channel B pin is connected to
  TP1/TP2 on this board; R23/R24/R25 (0 ohm) are probably not fitted. The FTDI I2C path cannot be
  used without a board change.
