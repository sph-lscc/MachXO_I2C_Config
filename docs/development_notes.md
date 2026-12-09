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

## 6. Open items

See [design_plan.md](design_plan.md), Section 6 (O1, closed: Feature Row over JTAG), and the hardware tests H0 to H6.
