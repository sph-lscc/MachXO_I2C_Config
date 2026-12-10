#!/usr/bin/env python3
"""Global I2C bus connectivity check for the MachXO4 Development Board, without
reconfiguring the FPGA.

FTDI channel B (BDBUS0 = FTDI_SCL, BDBUS1/BDBUS2 = FTDI_SDA, FPGA-EB-02073) holds one bus line
low at a time; FTDI channel A (JTAG) captures the MachXO4 pins with the boundary-scan SAMPLE
instruction (IEEE 1149.1, non-intrusive: the user design keeps running). If the line driven by
the FTDI shows up low on the FPGA balls, the path FTDI -> FSA4157 MUX (JP10) -> global bus
SCL0/SDA0 -> R35/R37 (B12/A12) and R98/R97 (K1/K2) is proven (FPGA-EB-02073 v1.1 Table 6.2;
the other SCL0/SDA0 resistors are not fitted).

Device data from the Lattice BSDL LFMXO4_110HC_CABGA484 (FPGA-MD-02108 v1.0, in docs/):
  IR length 8, SAMPLE = 0x1C, IDCODE = 0xE0, IDCODE value 0x712BE043,
  boundary length 760, input cells: B12/PT27C = 671, A12/PT27D = 669,
  K1/PL14B = 83, K2/PL14A = 81.

Usage: bus_connectivity.py --jtag URL --i2c URL [--khz F]
The board's FT2232H has no serial number: use the bus:address form (ftdi://ftdi:2232:<bus>:<addr>/1
and /2), which changes on re-plug.
"""
import argparse
import sys
import time

from pyftdi.bits import BitSequence
from pyftdi.ftdi import Ftdi
from pyftdi.jtag import JtagEngine

IR_LEN = 8
OP_SAMPLE = 0x1C
OP_IDCODE = 0xE0
IDCODE = 0x712BE043
BSR_LEN = 760
CELLS = {"B12 (SCL0, R35)": 671, "A12 (SDA0, R37)": 669,
         "K1 (SCL0, R98)": 83, "K2 (SDA0, R97)": 81}
SCL, SDA, SDA_IN = 0x01, 0x02, 0x04  # BDBUS0, BDBUS1, BDBUS2
OP_USERCODE = 0xC0


def bits_to_int(bs: BitSequence) -> int:
    # pyftdi BitSequence: index 0 is the first bit shifted out (LSB / cell 0).
    return sum(1 << i for i, b in enumerate(bs) if b)


def read_dr_int(jtag: JtagEngine, op: int, length: int) -> int:
    jtag.write_ir(BitSequence(op, msb=False, length=IR_LEN))
    value = bits_to_int(jtag.read_dr(length))
    jtag.go_idle()
    return value


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--jtag", required=True, help="FTDI URL of channel A, e.g. ftdi://ftdi:2232:3:1b/1")
    ap.add_argument("--i2c", required=True, help="FTDI URL of channel B, e.g. ftdi://ftdi:2232:3:1b/2")
    ap.add_argument("--khz", type=float, default=1000.0, help="TCK in kHz")
    ap.add_argument("--hold-ms", type=float, default=20.0)
    args = ap.parse_args()

    jtag = JtagEngine(frequency=args.khz * 1e3)
    jtag.configure(args.jtag)
    jtag.reset()
    bus = Ftdi()
    bus.open_mpsse_from_url(args.i2c, direction=0x00, initial=0x00, frequency=1e6)

    def drive(mask: int):
        bus.write_data(bytes([Ftdi.SET_BITS_LOW, 0x00, mask]))  # direction 1 = drive low
        time.sleep(args.hold_ms / 1000)

    def ftdi_view() -> int:
        bus.write_data(bytes([Ftdi.GET_BITS_LOW, Ftdi.SEND_IMMEDIATE]))
        return bus.read_data_bytes(1, attempt=10)[0]

    rc = 0
    try:
        idc = read_dr_int(jtag, OP_IDCODE, 32)
        print(f"IDCODE 0x{idc:08X} (expected 0x{IDCODE:08X}): {'OK' if idc == IDCODE else 'MISMATCH'}")
        if idc != IDCODE:
            return 2
        uc = read_dr_int(jtag, OP_USERCODE, 32)
        print(f"USERCODE 0x{uc:08X} ({uc.to_bytes(4, 'big').decode('ascii', 'replace')})")

        results = {}
        for name, mask in (("released", 0), ("SCL low", SCL), ("SDA low", SDA), ("released again", 0)):
            drive(mask)
            v = ftdi_view()
            bsr = read_dr_int(jtag, OP_SAMPLE, BSR_LEN)
            results[name] = bsr
            pins = "  ".join(f"{p.split()[0]}={(bsr >> c) & 1}" for p, c in CELLS.items())
            print(f"{name:15s} FTDI SCL={v & SCL and 1 or 0} SDA(B1)={v & SDA and 1 or 0} SDA(B2)={v & SDA_IN and 1 or 0}  FPGA: {pins}")
        drive(0)

        base = results["released"]
        for name in ("SCL low", "SDA low", "released again"):
            diff = results[name] ^ base
            cells = [i for i in range(BSR_LEN) if (diff >> i) & 1]
            print(f"cells changed vs released, {name}: {cells if cells else 'none'}")

        def bit(name, cell):
            return (results[name] >> cell) & 1

        checks = {
            "lines idle high at FPGA (pull-ups)": all(bit("released", c) for c in CELLS.values()),
            "SCL low reaches B12 and K1": bit("SCL low", 671) == 0 and bit("SCL low", 83) == 0,
            "SCL low leaves A12/K2 high": bit("SCL low", 669) == 1 and bit("SCL low", 81) == 1,
            "SDA low reaches A12 and K2": bit("SDA low", 669) == 0 and bit("SDA low", 81) == 0,
            "SDA low leaves B12/K1 high": bit("SDA low", 671) == 1 and bit("SDA low", 83) == 1,
            "lines released again": all(bit("released again", c) for c in CELLS.values()),
        }
        for k, ok in checks.items():
            print(f"{'PASS' if ok else 'FAIL'}  {k}")
        rc = 0 if all(checks.values()) else 1
        print("RESULT:", "PASS" if rc == 0 else "FAIL")
    finally:
        try:
            bus.write_data(bytes([Ftdi.SET_BITS_LOW, 0x00, 0x00]))
        finally:
            bus.close()
            jtag.close()
    return rc


if __name__ == "__main__":
    sys.exit(main())
