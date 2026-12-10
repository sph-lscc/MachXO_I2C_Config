# Design plan: I2C configuration update with a golden image in SPI flash

> Internal planning record. It refers to the development environment (the build host `lb`,
> the `lattice-prompt` MCP server) and to the reference copy of FPGA-RD-02190, which is not part
> of the repository.

## 1. Requirement (user, 2026-12-07, verbatim)

> I want to create a new reference design that achieves the following:
>
> - The design will target the MachXO3 Evaluation board attached to lb (LCMXO3LF-9400C)
> - A golden image will be stored in the SPI flash attached to the FPGA
> - A Primary image will be programmed into the device UFM via the Hardened I2C Interface
> - That primary image will enable the I2C Interface as a soft I2C target when the FPGA is running as demonstrated in the provided reference design
> - The soft I2C interface must be able to reprogram the Priamry image in UFM in the same manner as the hardened I2C interface (ie there should be interface compatibility)
> - The addresses of the hardened and soft I2C targets can be different. Other differences must be pproved before implementation

Follow-up answers (2026-12-07):
1. The I2C bus is driven by the second channel of the FT2232H that provides JTAG.
2. Board: MachXO3-9400 Development Board (FPGA-EB-02004).
3. Use the same pins for the soft and the hardened I2C target.

## 2. Interpretation

- "UFM" is read as the internal configuration flash (CFG sector) of the MachXO3LF. The UFM
  sector itself is not used. This was stated in the proposal and not objected to.
- "Same manner" means: the same command set, the same byte sequences and the same host tool,
  with at most the I2C address different.
- "Provided reference design" is FPGA-RD-02190, I2C to WISHBONE Configuration Interface Bridge.

## 3. Decisions

| Date | Decision | By |
| :-- | :-- | :-- |
| 2026-12-07 | Dual boot: primary in internal flash, golden in SPI flash at 0x010000 (`DUALBOOTGOLDEN=EXTERNAL`) | Proposal, approved |
| 2026-12-07 | Soft and hardened targets share balls B12/A12. Images use `I2C_PORT=DISABLE`, so the hardened port is available only while the Feature Row is erased (blank device) | User (same pins), consequence approved |
| 2026-12-07 | Soft target address 0x40, the same as the hardened port | Approved |
| 2026-12-07 | Approved differences: 7-bit addressing only, no configuration-logic reset address 0x43; transparent-mode updates only; possible NACK after REFRESH | Approved |
| 2026-12-07 | Host tool checks the Feature Row and writes it only when it differs | Approved; superseded 2026-12-09 |
| 2026-12-07 | JP10 not yet installed; proceed with everything that does not need the I2C bus | User; superseded 2026-12-09 |
| 2026-12-09 | O1 option (b): the configuration flash is programmed over I2C, the Feature Row once over JTAG. The host tool never writes the Feature Row (erase is CFG only, `0xE4`/`0xF8` never sent) | User |
| 2026-12-09 | JP10 is installed; the I2C tests H1 to H6 may run | User |
| 2026-12-10 | No pull-up resistors can be fitted to SCL0/SDA0. A blank device leaves the bus without pull-ups (weak pull-downs only), so the hardened I2C port cannot be used on this board: use JTAG where necessary. The primary image (CFG and Feature Row) is programmed over JTAG; I2C tests start once an image (with `PULLMODE=UP` on B12/A12) runs | User |

## 4. Architecture

```
FT2232H ch. B (BCBUS0/2) --JP10--> SCL0/SDA0 --R35/R37--> B12/A12
                                                            |
            blank device: hardened I2C configuration port (0x40)
            running image: i2c_cfg_core
                             I2C2WB_bridge (RD-02190, 0x40) -> config_EFB (WISHBONE configuration
                             interface) -> configuration logic
                             OSCH 26.60 MHz, power-on reset, LEDs
```

Images (one Diamond project `lscc/i2c_cfg.ldf`, three implementations, identical SYSCONFIG):

| Implementation | Stored in | USERCODE | LEDs D1..D7 |
| :-- | :-- | :-- | :-- |
| `golden` | SPI flash, 0x010000 (`.bit`) | `GLD1` | all on |
| `primary_a` | internal configuration flash (`.jed`) | `PRMA` | D1 |
| `primary_b` | internal configuration flash (`.jed`) | `PRMB` | D1, D2 |

D8 blinks in every image.

## 5. Verification plan

| Id | Test | Needs | Status |
| :-- | :-- | :-- | :-- |
| S1 | RTL simulation: soft target at 100 and 400 kHz against an EFB WISHBONE model; IDCODE, address filter, USERCODE, full transparent update, single-page read-back, Feature Row read, REFRESH | - | Passed |
| B1 | Diamond build of the three images, timing met | - | Passed |
| H0 | JTAG: IDCODE, program golden into SPI flash at 0x010000 | JTAG, JP8 (Flash CS) | Passed 2026-12-09 (IDCODE 0x612BE043; erase, program, verify of the golden image; `scripts/xcf/golden_spi_ftusb0.xcf`) |
| H1 | Bus scan and IDCODE through the hardened port on a blank device | JP10, external pull-ups | Not possible on this board (2026-12-10): no pull-ups on SCL0/SDA0 while blank; replaced by JTAG (decision 2026-12-10) |
| H2 | Program `primary_a` (CFG and Feature Row) over JTAG, `Erase,Program,Verify`; power cycle; then through the soft target: bus scan (0x40), IDCODE, USERCODE `PRMA`, Feature Row read | JTAG, JP10 | To do |
| H3 | Program `primary_b` through the soft target (0x40, same tool), REFRESH, USERCODE `PRMB` | JP10 | To do |
| H4 | Erase CFG through the soft target, REFRESH: golden boots (`GLD1`) | JP10 | To do |
| H5 | From the golden image, program `primary_a` through the soft target | JP10 | To do |
| H6 | Interrupt programming before DONE, REFRESH: golden boots | JP10 | To do |

## 6. Open items

- **O1** (closed 2026-12-09, option (b)) **Feature Row on a blank device.** The Lattice I2C embedded programming flow for this board
  (Deployment Tool output in the board's Raspberry Pi demo) does not write the Feature Row: it
  reads and compares it (`0xE7`, `0xFB`) and erases and programs only CFG and UFM. The bit order
  of `0xE4`/`0xF8` data relative to the JEDEC `E` field is therefore not confirmed. A blank device
  needs the Feature Row of the image (dual boot, `I2C_PORT=DISABLE`) before the soft target can
  use B12/A12. Options, for the user to decide:
  - (a) write the Feature Row through the hardened port, after confirming the bit order by
    reading back (`0xE7`/`0xFB`) a Feature Row that was programmed over JTAG;
  - (b) program the configuration flash through the hardened port and the Feature Row once over
    JTAG (as decided for the earlier `rd1046_xo3l_validation` work).
  - Decision: option (b). The Feature Row is not written before the device reboots into an
    image, because with an erased Feature Row the hardened port stays on B12/A12 at 0x40
    together with the soft target, and dual boot is not set. Hence the H2 order: CFG over I2C,
    Feature Row over JTAG, then REFRESH. The Radiant Programmer operation that writes only the
    Feature Row is to be confirmed before H2.
- **O2** (closed) SPI flash on the board: Cypress S25FL116K0XMFI04, 16 Mbit (U6, FPGA-EB-02004 bill of
  materials).
- **O3** Behaviour of the real WISHBONE configuration interface for page reads and busy timing
  (the simulation model is behavioural); confirmed by H3 and H5.

## 7. Close of the MachXO3 work (2026-12-10)

- H0 passed (golden image in SPI flash). H2 programming over JTAG passed (`primary_a` runs,
  USERCODE `PRMA`).
- The I2C tests cannot run on this board: R23, R24 and R25 (FT2232H channel B to FTDI_SCL /
  FTDI_SDA) are not fitted (confirmed by the user), so the board's USB I2C path does not exist,
  and no pull-ups can be added for a blank device. Evidence: `docs/development_notes.md`
  Sections 8 and 9, `logs/h1_*`, `logs/h2_*`.
- Decision (user): the project continues on the MachXO4 Development Board, branch `machxo4`.
  This state is tagged `machxo3-final`.
