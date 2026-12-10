# Design plan: I2C configuration update with a golden image in SPI flash (MachXO4 Development Board)

> Internal planning record. It refers to the development environment (the build host `lb`,
> the `lattice-prompt` MCP server) and to the reference copy of FPGA-RD-02190, which is not part
> of the repository.

Status: **approved** (user, 2026-12-10: "we go with the original plan"), decisions D1..D6; D7
added 2026-12-10 (user decision on O6). Branch `machxo4`.

## 1. Requirement

### 1.1 User statement (2026-12-10, verbatim)

> I have confirmed that R23,24,25 are NOT installed on this board. I have an alternative proposal.
> I do have a MachXO4 Evaluation board which does have these resistors fitted. Let's restart this
> project and target teh MachXO4 board instead.

> Official Name of the board is the "MachXO4 Development Board"

> Tag and commit the work done so far as proposed. Then create a new branch to contain the MachXO4
> work. This new work does not need to make comparisons to the MachXO3 design - it can be
> considered a new project. Propose the deisgn plan and proceed as before

### 1.2 Functional requirement (the project's original request of 2026-12-07, restated for this board)

- Target: the MachXO4 Development Board attached to `lb`.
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

### 1.3 Interpretation

- "UFM" in the original request is read as the internal configuration flash (CFG sector); the UFM
  sector is not used.
- "Same manner": the same command set, byte sequences and host tool; only the I2C address may
  differ.

## 2. Platform (grounded)

| Item | Value | Source |
| :-- | :-- | :-- |
| Device | LFMXO4-110HC-5BBG484C, IDCODE 0x712BE043 | FPGA-EB-02073; `lookup_device`; JTAG probe on `lb` 2026-12-09 |
| Toolchain | Radiant 2026.1.1 (Synplify Pro), Questa; Radiant Programmer 2026.1.1 | `lattice-tools check` |
| Configuration | one CFG sector, UFM, Feature Row; WISHBONE configuration access through the EFB at 0x70..0x75 | FPGA-TN-02393 Section 4, FPGA-TN-02403 |
| Hardened I2C target | 7-bit address 1000000 (0x40); I2C_PORT preserves it in user mode | FPGA-TN-02393 Sections 6, 7.2.4 |
| Dual boot (LFMXO4) | primary in internal flash, golden in SPI flash at offset **0x010000**; MASTER_SPI_PORT=ENABLE, DUALBOOTGOLDEN, CONFIGURATION=CFG | FPGA-TN-02393 Section 6.3.1, Table 6.3 |
| EFB IP | `lscc_efb` 1.3.0 (LFMXO4), Radiant IP tree `ip/LFMXO4/efb`; user guide FPGA-IPUG-02287 | `ip_search` |
| Clock | OSCH internal oscillator, NOM_FREQ 26.60 MHz (table value) | FPGA-TN-02391 Table 19.3 |
| Global I2C bus | SCL0 = B12 (PT27C_SCL), SDA0 = A12 (PT27D_SDA) through R35/R37; also K1 (SCL0) / K2 (SDA0) through R98/R97 (fitted, for ASC programming; unused balls in this design, weak pull-down); 2 kOhm resistors drawn at the FPGA's SCL/SDA in the schematic | FPGA-EB-02073 v1.1 Table 6.2, schematic, BOM |
| FTDI I2C path | channel B: FTDI_SCL = BDBUS0 (R23), FTDI_SDA = BDBUS1/BDBUS2 (R24/R25), switches U10/U11 with JP10 (USB_I2C_EN, LED D57) | FPGA-EB-02073 Table 6.1, schematic; R23..R25 fitted (user) |
| FTDI on `lb` | FT2232H without serial number; USB address changes on power cycle (3:27 until 2026-12-10, then 3:31, then 3:32: `ftdi://ftdi:2232:3:20/1` JTAG, `/2` I2C); channel B low byte reads all high | `uart-lb --list`; read-only level check 2026-12-10 |
| SPI flash | U6 W25Q64JV (64 Mbit, BOM line 88); CS# from CSSPIN (AA3) through **JP8** | FPGA-EB-02073 BOM and schematic |
| LEDs | XLED0..7 active low at G1, H2, J2, F4, H1, J1, G3, G4 (bank 5, 3.3 V) | FPGA-EB-02073 v1.1 Table 7.3, as used and proven on this board by `up_dn_cntr_xo4` |

User guide v1.1 is stored in `docs/` (2026-12-10); its LED table is the one used here (v1.0
differed).

## 3. Architecture

```
FT2232H ch. B (BDBUS0/1/2) --JP10, U10/U11--> SCL0/SDA0 --R35/R37--> B12/A12
                                                                         |
     blank device (Feature Row erased): hardened I2C configuration port, 0x40
     running image: i2c_cfg_core
         I2C2WB_bridge (FPGA-RD-02190) -> lscc_efb (WISHBONE configuration access 0x70..0x75)
         OSCH 26.60 MHz, power-on reset, LEDs (image identity, heartbeat)
```

- `I2C2WB_bridge.v` from FPGA-RD-02190, unchanged except the simulation-only `#100` delays
  removed. WISHBONE clock 26.6 MHz: at least 16 x SCL for 400 kHz (the bridge's limit is 1 MHz).
- The bridge assumes every EFB access completes in two clocks (it ignores `wb_ack`). Checked
  against the Lattice lfmxo4 EFB simulation model (2026-12-10, `src/tb/tb_efb_ack.sv`): every
  configuration-register access is acknowledged on the second edge, so no change is needed.
- REFRESH lockout (D7): the core watches the acknowledged WISHBONE writes. When a frame whose
  first byte is 0x79 is closed (0x70 <= 0x00), it sets `bridge_enable = 0` (SCL/SDA masked, SDA
  released): the target NACKs and makes no configuration access. The refresh reconfigures the
  device; if it does not happen, the target comes back after 2^23 clocks (about 315 ms).
  tREFRESH is 5.2 ms typical, 9.1 ms worst case for the LFMXO4-110 from internal flash
  (FPGA-DS-02125 Table 3.25); a fallback to the golden image (36 KB `.bit` at MCCLK 2.08 MHz)
  adds about 0.15 s.
- Top level and core in SystemVerilog; the bridge stays Verilog-2001.

### Images (one Radiant project, three implementations, identical sysCONFIG)

| Implementation | Stored in | USERCODE | LEDs |
| :-- | :-- | :-- | :-- |
| `golden` | SPI flash at 0x010000 (`.bit`) | `GLD1` | all on |
| `primary_a` | internal configuration flash (`.jed`) | `PRMA` | XLED0 |
| `primary_b` | internal configuration flash (`.jed`) | `PRMB` | XLED0, XLED1 |

XLED7 blinks in every image. sysCONFIG for all images: `CONFIGURATION=CFG`,
`MASTER_SPI_PORT=ENABLE`, `DUALBOOTGOLDEN=EXTERNAL` (primary first), `I2C_PORT=DISABLE`,
`JTAG_PORT=ENABLE`, `SLAVE_SPI_PORT=DISABLE`. B12/A12 with weak pull-ups in the images.

## 4. Proposed decisions (for approval)

| Id | Proposal | Reason |
| :-- | :-- | :-- |
| D1 | Soft target at **0x40**, the same address as the hardened port | One host command line for both; the two never coexist because the images set I2C_PORT=DISABLE |
| D2 | Images use `I2C_PORT=DISABLE`, so the hardened port answers only on a blank device (Feature Row erased) | Same pins, no address conflict |
| D3 | The configuration flash is programmed over I2C; the **Feature Row is programmed over JTAG** (Programmer operation "Program Feature Row", FPGA-TN-02393 Section 8.9.2) | A wrong Feature Row written over I2C could disable ports; the JTAG operation is the documented path |
| D4 | Transparent-mode updates only, 7-bit addressing only, no configuration-logic reset address | The bridge supports only these |
| D5 | Host tool renamed `scripts/xo4_cfg_i2c.py`, pyftdi `I2cController` on channel B, device addressed by USB bus/address | The FT2232H has no serial number |
| D6 | Radiant project in `lscc/`, constraints in `src/cst/*.pdc`, EFB generated into `src/ip/` | Project layout rules |
| D7 | Reload by REFRESH, not PROGRAMN (`SDM_PORT=DISABLE`); REFRESH lockout in the core, idle wait in the host tool (user decision 2026-12-10) | No access may reach the configuration logic during tREFRESH (FPGA-IPUG-02287 Table 6.15) |

### 4.1 Alternative considered and rejected (2026-12-10)

Soft and hardened targets at different addresses, with `I2C_PORT=ENABLE` so that the hardened port
is also available while an image runs. The hardened port then keeps B12/A12, so the soft target
would have to move to other pins (K1/K2 on the same global bus). Rejected by the user: "The I2C
pins must stay the same to enabel the FTDI connection therefore we go with the original plan".
Also noted: the EFB flash-access priority (primary I2C above WISHBONE, FPGA-IPUG-02287 Section 2.5)
would have needed a hardware test.

## 5. Verification plan

| Id | Test | Needs | Status |
| :-- | :-- | :-- | :-- |
| S1 | RTL simulation: soft target at 100 and 400 kHz; IDCODE, address filter, USERCODE, full transparent update, single-page read-back, Feature Row read, REFRESH and REFRESH lockout | - | **Passed** 2026-12-10 (lockout added the same day) |
| S2 | EFB WISHBONE cycle length with the Lattice EFB model (O4) | - | **Passed** 2026-12-10 |
| B1 | Radiant build of the three images; `validate_topology` and `validate_timing` pass | - | **Passed** 2026-12-10 |
| T0 | Read-only: JTAG IDCODE; FTDI line levels; bus level at B12/A12 (JTAG SAMPLE); FTDI pulls SCL/SDA low and B12/A12 follow | JTAG, JP10 | **Passed** 2026-12-10 |
| T1 | Program golden into SPI flash at 0x010000 over JTAG | JP8 | **Passed** 2026-12-10 |
| T2 | Erase internal flash and Feature Row over JTAG (blank device); I2C scan and IDCODE through the hardened port | JP10 | **Passed** 2026-12-10 (IDCODE 0x712BE043 through the hardened port, after the O8 tool fix) |
| T3 | Program `primary_a` CFG through the hardened port (`--verify`); Feature Row over JTAG; REFRESH; USERCODE `PRMA` through the soft target | JP10, JTAG | **Passed** 2026-12-10 (CFG through the hardened port, verified; Feature Row over JTAG; `PRMA` and full verify through the soft target; REFRESH returns `PRMA`) |
| T4 | Program `primary_b` through the soft target; REFRESH; USERCODE `PRMB` | JP10 | **Passed** 2026-12-10 (programmed and verified through the soft target; REFRESH loads `PRMB`) |
| T5 | Erase CFG through the soft target; REFRESH: golden boots (`GLD1`) | JP10, JP8 | **Passed** 2026-12-10 (`GLD1`; status bit 22 SPIm Fail 1 set) |
| T6 | From the golden image, program `primary_a` through the soft target | JP10 | **Passed** 2026-12-10 (programmed and verified from golden; REFRESH loads `PRMA`, SPIm Fail 1 cleared) |
| T7 | Interrupt programming before DONE; REFRESH: golden boots | JP10, JP8 | Step 1 (1000 of 2247 pages, no DONE) **passed** 2026-12-10; REFRESH to do |

Hardware writes (T1..T7) are run only after confirmation, one step at a time.

## 6. Open items

- O1: closed 2026-12-10: JP8 and JP10 are installed (user).
- O2: closed 2026-12-10: FPGA-EB-02073 v1.1 downloaded to `docs/` (user: "use latest document");
  it confirms the LED balls (Table 7.3) and the SCL0/SDA0 connections.
- O3: closed 2026-12-10: memory type `Advanced Security Keys Programming`, access mode
  `Feature Rows Programming`, operation `Program Feature Row` (`scripts/xcf/t3_*_feature_row.xcf`);
  `Read Feature Row` with the same structure ran without errors, no scan-filled setup needed.
- O4: closed 2026-12-10 (S2): ack on the second edge for every access.
- O5: closed 2026-12-10: BSDL FPGA-MD-02108 v1.0 (`LFMXO4_110HC_CABGA484.bsm`) downloaded to
  `docs/` (user: "Download the necessary BSDL files as needed"). B12/PT27C = cell 671,
  A12/PT27D = cell 669, BSR length 760, SAMPLE 0x1C; the JTAG scripts are retargeted.
- O6: closed 2026-12-10, decision D7 (user: "Use a Refresh cycle not the PROGRAMN pin. Update
  the design if necessary to include support for this"). `SDM_PORT=DISABLE` stays; the bitgen
  warning about PROGRAMN/DONE/INITN is accepted. Reload is by REFRESH (0x79 00 00). Design
  update: FPGA-IPUG-02287 Table 6.15 states that any configuration access during tREFRESH aborts
  the refresh and leaves the device unprogrammed, so the core now disables the soft target after
  a REFRESH frame (REFRESH lockout, Section 3) and the host tool keeps the bus idle for
  `--refresh-wait` (default 300 ms) before reading USERCODE.
- O7 (design check for future software releases): the MachXO4 EFB simulation model may not
  return the correct device ID; it was ported incorrectly from the MachXO3 model (known issue,
  user 2026-12-10). Radiant 2026.1.1 returns 0x012B2043 instead of 0x712BE043, so S2 does not
  check the value. A fix is scheduled, but the release is not known: re-run S2 with each new
  Radiant release and, once the model returns 0x712BE043, make `tb_efb_ack` require it.
- O8: closed 2026-12-10 (T2): on the blank device the hardened configuration I2C target holds SCL low
  (clock stretch) after the host tool's former read-probe `scan` (a blind read, FPGA-TN-02393
  Section 6.5); the FT2232H master (pyftdi) cannot follow clock stretching. The tool now never
  reads without a command and checks the lines first. Next: power cycle, then IDCODE as the first
  transaction. Result after the power cycle: IDCODE, USERCODE, status, Feature Row and the
  write-probe scan all work and SCL stays high, so no test-setup change is needed.
