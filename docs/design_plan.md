# Design plan: I2C configuration update with a golden image in SPI flash (MachXO4 Development Board)

> Internal planning record. It refers to the development environment (the build host `lb`,
> the `lattice-prompt` MCP server) and to the reference copy of FPGA-RD-02190, which is not part
> of the repository.

Status: **approved** 2026-12-10 (decisions D1..D7) and **completed** 2026-12-10: every planned
simulation, build and hardware test passed (Section 5). Results:
[development_notes.md](development_notes.md).

## 1. Requirement

### 1.1 Functional requirement

- Target: the MachXO4 Development Board (FPGA-EB-02073).
- A golden image is stored in the SPI flash attached to the FPGA.
- A primary image is programmed into the device's internal configuration flash through the
  hardened I2C interface.
- The primary image provides a soft I2C target while the FPGA runs, using the reference design
  FPGA-RD-02190 (I2C to WISHBONE configuration interface bridge).
- The soft I2C target can reprogram the primary image in the same manner as the hardened I2C
  interface (interface compatibility).
- The hardened and soft target addresses may differ. Any other difference needs approval before
  implementation.
- The I2C host is the second channel (B) of the board's FT2232H, which also provides JTAG.
- The soft and hardened targets use the same pins.
- Reload by a REFRESH command, not by the PROGRAMN pin (user decision 2026-12-10, D7).

### 1.2 Interpretation

- "UFM" in the original request is read as the internal configuration flash (CFG sector); the UFM
  sector is not used.
- "Same manner": the same command set, byte sequences and host tool; only the I2C address may
  differ.

## 2. Platform (grounded)

| Item | Value | Source |
| :-- | :-- | :-- |
| Device | LFMXO4-110HC-5BBG484C, IDCODE 0x712BE043 | FPGA-EB-02073; `lookup_device`; JTAG probe on `lb` |
| Toolchain | Radiant 2026.1.1 (Synplify Pro), Questa; Radiant Programmer 2026.1.1 | `lattice-tools check` |
| Configuration | one CFG sector, UFM, Feature Row; WISHBONE configuration access through the EFB at 0x70..0x75 | FPGA-TN-02393 Section 4, FPGA-TN-02403 |
| Hardened I2C target | 7-bit address 1000000 (0x40); 0x41/0x43 are its other addresses (Table 6.5); I2C_PORT preserves it in user mode | FPGA-TN-02393 Sections 6, 7.2.4 |
| Dual boot (LFMXO4) | primary in internal flash, golden in SPI flash at offset **0x010000**; MASTER_SPI_PORT=ENABLE, DUALBOOTGOLDEN, CONFIGURATION=CFG | FPGA-TN-02393 Section 6.3.1, Table 6.3 |
| EFB IP | `lscc_efb` 1.3.0 (LFMXO4); user guide FPGA-IPUG-02287 | `ip_search` |
| Clock | OSCH internal oscillator, NOM_FREQ 26.60 MHz (table value) | FPGA-TN-02391 Table 19.3 |
| Global I2C bus | SCL0 = B12 (PT27C_SCL), SDA0 = A12 (PT27D_SDA) through R35/R37; also K1/K2 through R98/R97 (fitted, for ASC programming; unused balls in this design); ASC device U7 answers 0x60 | FPGA-EB-02073 v1.1 Table 6.2; scan on the board |
| FTDI I2C path | channel B: FTDI_SCL = BDBUS0 (R23), FTDI_SDA = BDBUS1/BDBUS2 (R24/R25), switches U10/U11 with JP10 (USB_I2C_EN, LED D57) | FPGA-EB-02073 Table 6.1, schematic |
| FTDI on `lb` | FT2232H without serial number; addressed by USB bus:address (`ftdi://ftdi:2232:<bus>:<addr>/1` JTAG, `/2` I2C), which changes on every power cycle | `uart-lb --list` |
| SPI flash | U6 W25Q64JV (64 Mbit); CS# from CSSPIN (AA3) through **JP8** | FPGA-EB-02073 BOM and schematic |
| LEDs | XLED0..7 active low at G1, H2, J2, F4, H1, J1, G3, G4 (bank 5, 3.3 V) | FPGA-EB-02073 v1.1 Table 7.3 |
| Jumpers | JP8 and JP10 installed | user, 2026-12-10 |

## 3. Architecture

Block diagram: [i2c_cfg_setup.svg](i2c_cfg_setup.svg).

- `I2C2WB_bridge.v` from FPGA-RD-02190, unchanged except the simulation-only `#100` delays
  removed. WISHBONE clock 26.6 MHz: at least 16 x SCL for 400 kHz (the bridge's limit is 1 MHz).
- The bridge assumes every EFB access completes in two clocks (it ignores `wb_ack`). Checked
  against the Lattice lfmxo4 EFB simulation model (S2): every configuration-register access is
  acknowledged on the second edge, and only there (an acknowledge on the first edge would give
  two accesses per strobe; O9).
- REFRESH lockout (D7): the core watches the acknowledged WISHBONE writes. When a frame whose
  first byte is 0x79 is closed (0x70 <= 0x00), it sets `bridge_enable = 0` (SCL/SDA masked, SDA
  released): the target NACKs and makes no configuration access. The refresh reconfigures the
  device; if it does not happen, the target comes back after 2^23 clocks (about 315 ms).
  tREFRESH is 5.2 ms typical, 9.1 ms worst case for the LFMXO4-110 from internal flash
  (FPGA-DS-02125 Table 3.25); a fallback to the golden image (36 KB `.bit` at MCCLK 2.08 MHz)
  adds about 0.15 s. The host tool keeps the bus idle for 300 ms.
- Top level and core in SystemVerilog; the bridge stays Verilog-2001.

### Images (one Radiant project, three implementations, identical sysCONFIG)

| Implementation | Stored in | USERCODE | LEDs |
| :-- | :-- | :-- | :-- |
| `golden` | SPI flash at 0x010000 (`.bit`) | `GLD1` | XLED0..XLED6 |
| `primary_a` | internal configuration flash (`.jed`) | `PRMA` | XLED0 |
| `primary_b` | internal configuration flash (`.jed`) | `PRMB` | XLED0, XLED1 |

XLED7 blinks in every image. sysCONFIG for all images: `CONFIGURATION=CFG`,
`MASTER_SPI_PORT=ENABLE`, `DUALBOOTGOLDEN=EXTERNAL` (primary first), `I2C_PORT=DISABLE`,
`JTAG_PORT=ENABLE`, `SLAVE_SPI_PORT=DISABLE`. B12/A12 with weak pull-ups in the images.

## 4. Decisions

| Id | Decision | Reason |
| :-- | :-- | :-- |
| D1 | Soft target at **0x40**, the same address as the hardened port | One host command line for both; the two never coexist because the images set I2C_PORT=DISABLE |
| D2 | Images use `I2C_PORT=DISABLE`, so the hardened port answers only on a blank device (Feature Row erased) | Same pins, no address conflict |
| D3 | The configuration flash is programmed over I2C; the **Feature Row is programmed over JTAG** (Programmer operation "Program Feature Row", FPGA-TN-02393 Section 8.9.2) | A wrong Feature Row written over I2C could disable ports; the JTAG operation is the documented path |
| D4 | Transparent-mode updates only, 7-bit addressing only, no configuration-logic reset address | The bridge supports only these |
| D5 | Host tool `scripts/xo4_cfg_i2c.py`, pyftdi `I2cController` on channel B, device addressed by USB bus/address | The FT2232H has no serial number |
| D6 | Radiant project in `lscc/`, constraints in `src/cst/*.pdc`, EFB generated into `src/ip/` | Project layout rules |
| D7 | Reload by REFRESH, not PROGRAMN (`SDM_PORT=DISABLE`); REFRESH lockout in the core, idle wait in the host tool (user decision 2026-12-10) | No access may reach the configuration logic during tREFRESH (FPGA-IPUG-02287 Table 6.15) |

Alternative considered and rejected (user, 2026-12-10): soft and hardened targets at different
addresses with `I2C_PORT=ENABLE`. The hardened port would then keep B12/A12 and the soft target
would have to move to other pins, but the I2C pins must stay the same for the FTDI connection.

## 5. Verification plan and results

| Id | Test | Needs | Result (2026-12-10) |
| :-- | :-- | :-- | :-- |
| S1 | RTL simulation: soft target at 100 and 400 kHz; IDCODE, address filter, USERCODE, full transparent update, single-page read-back, Feature Row read, REFRESH and REFRESH lockout | - | **Passed** |
| S2 | EFB WISHBONE cycle length with the Lattice EFB model; fails on an ack on the first edge, no ack by the second, or an ack after STB (O9) | - | **Passed** (ack on the second edge only) |
| B1 | Radiant build of the three images; `validate_topology` and `validate_timing` pass | - | **Passed** |
| T0 | Read-only: JTAG IDCODE; bus level at B12/A12 (JTAG SAMPLE); FTDI pulls SCL/SDA low and B12/A12 follow | JTAG, JP10 | **Passed** |
| T1 | Program golden into SPI flash at 0x010000 over JTAG | JP8 | **Passed** |
| T2 | Erase internal flash and Feature Row over JTAG (blank device); I2C scan and IDCODE through the hardened port | JP10 | **Passed** |
| T3 | Program `primary_a` CFG through the hardened port (`--verify`); Feature Row over JTAG; REFRESH; USERCODE `PRMA` through the soft target | JP10, JTAG | **Passed** |
| T4 | Program `primary_b` through the soft target; REFRESH; USERCODE `PRMB` | JP10 | **Passed** |
| T5 | Erase CFG through the soft target; REFRESH: golden boots (`GLD1`) | JP10, JP8 | **Passed** |
| T6 | From the golden image, program `primary_a` through the soft target; REFRESH: `PRMA` | JP10 | **Passed** |
| T7 | Interrupt programming before DONE; REFRESH: golden boots | JP10, JP8 | **Passed** |

Hardware writes (T1..T7) were run only after confirmation, one step at a time.

## 6. Open items

- O7 (design check for future software releases): the MachXO4 EFB simulation model may not
  return the correct device ID; it was ported incorrectly from the MachXO3 EFB model (known
  issue, user 2026-12-10). Radiant 2026.1.1 returns 0x012B2043 instead of 0x712BE043, so S2 does
  not check the value. A fix is scheduled, but the release is not known: re-run S2 with each new
  Radiant release and, once the model returns 0x712BE043, make `tb_efb_ack` require it.
- O9 (to address on a later visit, noted 2026-12-10): the bridge's fixed two-clock WISHBONE
  access depends on the EFB acknowledging in the second clock. That holds for `efb_cfg` here
  (O4 closed), but it is not checked by the design.
  - Found in the Nokia PTM3 project (branch `feature/i2c_target`, `docs/i2c_target_plan.md`,
    Section 3 item 2). There the same bridge reaches `EFB_INTF` (UFM enabled) at 8 MHz through a
    WISHBONE crossbar. The simulation model acknowledged in the **first** clock, so every access
    happened twice: TXDR bytes were written twice, RXDR bytes were read twice, and IDCODE read
    as `2b6043ff`.
  - Not yet known whether the UFM set-up or the 8 MHz clock causes the faster acknowledge.
  - The REFRESH lockout in `i2c_cfg_core.sv` (`wb_wr_done`) relies on the same assumption.
  - Not a fault of this design as built: S2 shows the acknowledge on the second edge, and the
    hardware tests read IDCODE and USERCODE correctly and programmed through the soft target,
    which double accesses would have corrupted.
  - Interim step, done 2026-12-10: `tb_efb_ack` (S2) now also fails on an acknowledge on the
    first edge (the double-access case, which it previously accepted) and on an acknowledge after
    STB is released; re-run passed. S2 is re-run with each Radiant release (O7), so a change in
    the EFB model's acknowledge timing is caught there.
  - Do the fix below when the EFB set-up or the WISHBONE clock of this design changes, when the
    PTM3 adapter is final (one shared file), or before the next release.
  - Suggested fix:
    1. Leave `I2C2WB_bridge.v` (FPGA-RD-02190) unchanged.
    2. Add a module, for example `src/rtl/wb_one_access.sv`, between `u_bridge` and `u_efb`. It
       passes exactly one access per bridge strobe, holds the read data until the strobe ends,
       and sets a sticky error if a strobe ends without an acknowledge. Take `wb_wr_done` from
       its output. The PTM3 adapter in `src/i2c_cfg_target/i2c_cfg_target.sv` is a working
       version; afterwards both projects should share the one file.
    3. Extend `tb_efb_ack` with a behavioural slave with an acknowledge delay of 1, 2 and
       3 clocks. Check one access per strobe and correct read data for each; the error flag
       must stay low for 1 and 2 clocks and be set for 3. Re-run `sim/rtl` and `sim/efb_ack`.
       Bring the error flag to a visible output (for example an LED), so it can be seen on the
       board.
       Optional: run `efb_cfg` at 8 MHz to find the cause.
    4. Rebuild the three images, check timing and topology, and repeat T1, T5, T6 and T7 on the
       board (each hardware step confirmed first). T6 (full program through the soft target,
       USERCODE check) exercises the changed access path most completely.
    5. Work on a branch (for example `fix/wb_single_access`) and record the change in
       `docs/development_notes.md` and in the comments that say the acknowledge is not needed.

Closed 2026-12-10:
- O1: JP8 and JP10 installed (user).
- O2: board guide FPGA-EB-02073 v1.1 stored in `docs/` (user: "use latest document").
- O3: Feature Row chain file: memory type `Advanced Security Keys Programming`, access mode
  `Feature Rows Programming`, operation `Program Feature Row`.
- O4: EFB ack timing (S2).
- O5: BSDL FPGA-MD-02108 stored in `docs/` (user: "Download the necessary BSDL files as needed").
- O6: reload by REFRESH (decision D7).
- O8: host tool changed to write-only address probes (development notes, Section 8).
