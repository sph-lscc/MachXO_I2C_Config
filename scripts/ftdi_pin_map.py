#!/usr/bin/env python3
"""Find which FT2232H channel B pin reaches the global I2C bus (MachXO3-9400 Development Board).

Each channel B pin (BDBUS0..7, BCBUS0..7) is held low in turn for --hold-ms (open drain: only the
direction bit is set, the output value is 0), while channel A (JTAG) captures B12/A12/K1/K2 with
the boundary-scan SAMPLE instruction (non-intrusive). Needs a running image that pulls the bus up.
Cell numbers from the Lattice BSDL LCMXO3LF_9400C_XXBG484 rev 1.1 (see bus_connectivity.py).
"""
import sys
import time

from pyftdi.ftdi import Ftdi
from pyftdi.jtag import JtagEngine
from bus_connectivity import CELLS, IDCODE, OP_IDCODE, OP_SAMPLE, BSR_LEN, read_dr_int

JTAG_URL = "ftdi://ftdi:2232:FT_XO33CYK16/1"
I2C_URL = "ftdi://ftdi:2232:FT_XO33CYK16/2"


def main() -> int:
    hold = 0.02
    jtag = JtagEngine(frequency=1e6)
    jtag.configure(JTAG_URL)
    jtag.reset()
    bus = Ftdi()
    bus.open_mpsse_from_url(I2C_URL, direction=0x00, initial=0x00, frequency=1e6)

    def set_dirs(low: int, high: int):
        bus.write_data(bytes([Ftdi.SET_BITS_LOW, 0x00, low, Ftdi.SET_BITS_HIGH, 0x00, high]))
        time.sleep(hold)

    def ftdi_view():
        bus.write_data(bytes([Ftdi.GET_BITS_LOW, Ftdi.GET_BITS_HIGH, Ftdi.SEND_IMMEDIATE]))
        d = bus.read_data_bytes(2, attempt=10)
        return d[0], d[1]

    try:
        idc = read_dr_int(jtag, OP_IDCODE, 32)
        print(f"IDCODE 0x{idc:08X}: {'OK' if idc == IDCODE else 'MISMATCH'}")
        if idc != IDCODE:
            return 2
        tests = [("released", 0, 0)] + [(f"BDBUS{i} low", 1 << i, 0) for i in range(8)] \
            + [(f"BCBUS{i} low", 0, 1 << i) for i in range(8)] + [("released again", 0, 0)]
        hits = []
        for name, lo, hi in tests:
            set_dirs(lo, hi)
            vl, vh = ftdi_view()
            bsr = read_dr_int(jtag, OP_SAMPLE, BSR_LEN)
            set_dirs(0, 0)
            pins = {p.split()[0]: (bsr >> c) & 1 for p, c in CELLS.items()}
            low = [p for p, v in pins.items() if v == 0]
            print(f"{name:15s} FTDI BDBUS={vl:08b} BCBUS={vh:08b}  FPGA "
                  + " ".join(f"{p}={v}" for p, v in pins.items()) + (f"  <-- {low}" if low else ""))
            if low and "released" not in name:
                hits.append((name, low))
        print("pins reaching the bus:", hits or "none")
    finally:
        try:
            bus.write_data(bytes([Ftdi.SET_BITS_LOW, 0x00, 0x00, Ftdi.SET_BITS_HIGH, 0x00, 0x00]))
        finally:
            bus.close()
            jtag.close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
