#!/usr/bin/env python3
"""MachXO4 configuration over I2C: one host tool for the hardened I2C port and the soft target.

Both targets accept the same commands (FPGA-TN-02393 Table 8.2), so every operation here is the
same byte sequence for either; only --addr could differ (both are 0x40 in this design).

Transport: FT2232H channel B on the MachXO4 Development Board (FPGA-EB-02073). FTDI_SCL is
BDBUS0 and FTDI_SDA is BDBUS1/BDBUS2 (the standard MPSSE I2C wiring, through R23..R25 and the
U10/U11 switches), connected to SCL0/SDA0 (balls B12/A12) only when jumper JP10 is installed
(LED D57 on). The tool uses pyftdi's I2cController on interface 2. pyftdi drives SCL from the
FT2232H and cannot follow clock stretching. The hardened configuration I2C target does stretch
SCL: on the blank device a read probe at 0x40 (a "blind read", which FPGA-TN-02393 Section 6.5
says to avoid) can leave it holding SCL low until power-off. The tool
therefore never reads without first sending a command, and checks that SCL and SDA are both
idle high (FTDI pins released) before it opens the bus; it stops with an error otherwise.

Commands
  lines                         report SCL/SDA with the FTDI pins released (no bus traffic)
  scan                          address probe 0x08..0x77 (START, address + write, STOP; no data)
  idcode | usercode | status    read-only queries
  featurerow                    read the Feature Row and FEABITS (read-only)
  program --jed F [--verify] [--refresh] [--stop-after N]
                                transparent-mode update of the configuration flash from a JEDEC file;
                                --stop-after N (test only) stops after N pages without USERCODE/DONE
  erase                         erase the configuration flash only (CFG, 0E 04 00 00; never the
                                Feature Row); the running image keeps running until a reload
  verify  --jed F               read back the Feature Row and the configuration flash and compare (read-only)
  refresh                       send REFRESH (0x79): the device reloads from its flash; then wait
                                --refresh-wait ms with the bus idle and read USERCODE

Options: --url (default $XO4_I2C_URL or ftdi://ftdi:2232/2; the board's FT2232H has no serial
number, so give the bus:address form, e.g. ftdi://ftdi:2232:<bus>:<addr>/2, which changes on
re-plug or power cycle), --addr (default 0x40), --khz (default 100), --refresh-wait MS (default
300), --dry-run (print the transactions instead of using the bus), --log FILE.

Exit codes: 0 pass, 1 verify/program failure, 3 bus not idle (a line held low).

Procedure choices that keep the two targets identical (see Readme.md, "Host programming tool"):
  * Transparent mode only (0x74 08 00); the soft target cannot use offline mode.
  * Flash read-back uses single-page reads (Set Address 0xB4, then 0x73 00 00 01 + 16 bytes),
    because multi-page reads return extra undefined and dummy bytes on the hardened I2C port
    but not on the WISHBONE interface (FPGA-TN-02393, Reading Flash Pages).
  * Busy is polled with 0xF0 (bit 7); no fixed delays.
  * The Feature Row is read and compared but never written: erase is CFG only (0x0E 04 00 00),
    and 0xE4/0xF8 are never sent. The Feature Row is programmed over JTAG (design plan D3).
"""
import argparse
import os
import re
import sys
import time

IDCODE_LFMXO4_110 = 0x712BE043


# ----------------------------------------------------------------------------------------------
# Transports
# ----------------------------------------------------------------------------------------------
class FtdiI2c:
    """I2C master on FT2232H channel B, low byte, with pyftdi's I2cController.

    Board wiring (FPGA-EB-02073): FTDI_SCL = BDBUS0 (R23), FTDI_SDA = BDBUS1 (R24) and BDBUS2
    (R25). This is the standard MPSSE I2C wiring (SCL, SDA out, SDA in), so the pyftdi
    controller is used as is.
    """

    def __init__(self, url: str, khz: float):
        from pyftdi.i2c import I2cController, I2cNackError  # here so --dry-run needs no pyftdi
        self.Nack = I2cNackError
        self.ctrl = I2cController()
        self.ctrl.configure(url, frequency=khz * 1e3)
        self.ports = {}

    def _port(self, addr: int):
        if addr not in self.ports:
            self.ports[addr] = self.ctrl.get_port(addr)
        return self.ports[addr]

    def transfer(self, addr: int, wr: bytes, nrd: int = 0):
        """START addr+W wr... [Sr addr+R rd...] STOP. Returns (acks, data); acks is [False] on NACK."""
        port = self._port(addr)
        try:
            if nrd:
                data = port.exchange(wr, nrd) if wr else port.read(nrd)
            else:
                port.write(wr)
                data = b""
        except self.Nack:
            return [False], bytes([0xFF] * nrd)
        return [True], bytes(data)

    def probe(self, addr: int) -> bool:
        """Address-only write probe: START, address + W, STOP. No data byte, no read."""
        return self.ctrl.poll(addr, write=True)

    def close(self):
        self.ctrl.close()


class DryRun:
    """Prints transactions; reads return zeros (busy clear, status OK)."""

    def __init__(self):
        self.n = 0

    def transfer(self, addr, wr, nrd=0):
        self.n += 1
        return [True] * (1 + len(wr) + (1 if nrd else 0)), bytes(nrd)

    def close(self):
        pass


# ----------------------------------------------------------------------------------------------
# Configuration commands (FPGA-TN-02393 Table 8.2)
# ----------------------------------------------------------------------------------------------
class Xo4Cfg:
    def __init__(self, bus, addr: int, log=None, dry=False):
        self.bus, self.addr, self.log, self.dry = bus, addr, log, dry
        self.count = 0

    def _x(self, wr: bytes, nrd: int = 0, quiet=False) -> bytes:
        acks, data = self.bus.transfer(self.addr, wr, nrd)
        self.count += 1
        line = f"W {wr.hex(' ')}" + (f" | R {data.hex(' ')}" if nrd else "")
        if self.log:
            self.log.write(line + "\n")
        if self.dry and not quiet:
            print(line)
        if not all(acks):
            raise IOError(f"NACK from 0x{self.addr:02X} in [{line}], acks={acks}")
        return data

    def cmd(self, *b, data=b"", nrd=0, quiet=False):
        return self._x(bytes(b) + bytes(data), nrd, quiet)

    def idcode(self):
        return int.from_bytes(self.cmd(0xE0, 0, 0, 0, nrd=4), "big")

    def usercode(self):
        return int.from_bytes(self.cmd(0xC0, 0, 0, 0, nrd=4), "big")

    def status(self):
        return int.from_bytes(self.cmd(0x3C, 0, 0, 0, nrd=4), "big")

    def wait_busy(self, what, timeout=10.0):
        t0 = time.monotonic()
        while True:
            if not (self.cmd(0xF0, 0, 0, 0, nrd=1, quiet=True)[0] & 0x80):
                return
            if time.monotonic() - t0 > timeout:
                raise TimeoutError(f"device still busy after {what}")

    def feature_row(self):
        return self.cmd(0xE7, 0, 0, 0, nrd=8), self.cmd(0xFB, 0, 0, 0, nrd=2)


def describe_status(s):
    """Fields from FPGA-TN-02393 Table 8.3 (LFMXO4 status register)."""
    return (f"0x{s:08X} (DONE={s >> 8 & 1}, enabled={s >> 9 & 1}, busy={s >> 12 & 1}, "
            f"fail={s >> 13 & 1}, SDM_EN={s >> 19 & 1}, primary_fail={s >> 22 & 1}, "
            f"BSE={s >> 23 & 7})")


# ----------------------------------------------------------------------------------------------
# JEDEC file
# ----------------------------------------------------------------------------------------------
class Jedec:
    def __init__(self, path):
        t = open(path).read()
        head, sep, _ = t.partition("NOTE END CONFIG DATA")
        if not sep:
            raise ValueError("no 'NOTE END CONFIG DATA' in JEDEC file")
        rows = re.findall(r"^[01]{128}$", head, re.M)
        # Bit 0 is the left-most character and is the MSB of the first byte on byte-wide ports
        # (checked against the Lattice Deployment Tool I2C data of the board's demo design).
        self.pages = [bytes(int(r[i:i + 8], 2) for i in range(0, 128, 8)) for r in rows]
        m = re.search(r"^E([01]{64})\s*([01]{16})\*", t, re.M)
        self.fr_bits, self.fea_bits = (m.group(1), m.group(2)) if m else (None, None)
        u = re.search(r"^U([AH]?)(.+?)\*", t, re.M)
        self.usercode = None
        if u:
            kind, val = u.groups()
            if kind == "A":
                self.usercode = int.from_bytes(val.encode("ascii")[:4].ljust(4, b"\0"), "big")
            elif kind == "H":
                self.usercode = int(val, 16)
            else:
                self.usercode = int(val, 2)
        dev = re.search(r"NOTE DEVICE NAME:\s*(\S+)\*", t)
        self.device = dev.group(1) if dev else "?"

    @staticmethod
    def e_field_bytes(bits):
        """E-field (Feature Row, FEABITS) string to the bytes the device returns over I2C.

        The first character is bit 0 (LSB). Found on the board in T3: the JEDEC FEABITS string
        0000010001110000, programmed with the Radiant Programmer, reads back as 0x0E20 over I2C
        (0xFB); the configuration pages use the opposite order (see __init__).
        """
        return int(bits[::-1], 2).to_bytes(len(bits) // 8, "big")

    @staticmethod
    def bits_to_bytes(bits):
        return bytes(int(bits[i:i + 8], 2) for i in range(0, len(bits), 8))


# ----------------------------------------------------------------------------------------------
# Operations
# ----------------------------------------------------------------------------------------------
def check_idcode(x: Xo4Cfg, dry):
    idc = x.idcode()  # also flushes the receive FIFO after power-up (FPGA-TN-02393)
    print(f"IDCODE   0x{idc:08X}")
    if not dry and idc != IDCODE_LFMXO4_110:
        raise RuntimeError(f"unexpected IDCODE 0x{idc:08X} (expected 0x{IDCODE_LFMXO4_110:08X})")


def compare_feature_row(x: Xo4Cfg, jed: Jedec):
    fr, fea = x.feature_row()
    exp_fr, exp_fea = Jedec.e_field_bytes(jed.fr_bits), Jedec.e_field_bytes(jed.fea_bits)
    same = fr == exp_fr and fea == exp_fea
    print(f"Feature Row device {fr.hex()} / FEABITS {fea.hex()}; "
          f"JEDEC {exp_fr.hex()} / {exp_fea.hex()} -> {'same' if same else 'DIFFERENT'}")
    return same, exp_fr, exp_fea


def verify(x: Xo4Cfg, jed: Jedec):
    bad = 0
    for p, page in enumerate(jed.pages):
        x.cmd(0xB4, 0, 0, 0, data=bytes([0x00, 0x00, p >> 8 & 0x3F, p & 0xFF]), quiet=True)
        got = x.cmd(0x73, 0x00, 0x00, 0x01, nrd=16, quiet=True)
        if got != page and not x.dry:
            bad += 1
            if bad <= 5:
                print(f"  page {p}: read {got.hex()} expected {page.hex()}")
    print(f"verify: {len(jed.pages)} pages, {bad} different")
    return bad == 0


def program(x: Xo4Cfg, jed: Jedec, do_verify: bool, stop_after: int = 0):
    print(f"JEDEC    {jed.device}, {len(jed.pages)} configuration pages, "
          f"USERCODE 0x{jed.usercode:08X}")
    check_idcode(x, x.dry)
    x.cmd(0x74, 0x08, 0x00)                                   # enable, transparent, flash
    same, _, _ = compare_feature_row(x, jed)
    if not same:
        print("note: Feature Row differs from the JEDEC file; it is not written over I2C. "
              "Program it over JTAG (design plan D3, O3).")
    erase = 0x04                                              # CFG only, never the Feature Row
    x.cmd(0x0E, erase, 0x00, 0x00)
    x.wait_busy("erase", timeout=60)
    print(f"erased   operand 0x{erase:02X}0000, status {describe_status(x.status())}")
    x.cmd(0x46, 0, 0, 0)                                      # page pointer to CFG page 0
    t0 = time.monotonic()
    for p, page in enumerate(jed.pages):
        x.cmd(0x70, 0x00, 0x00, 0x01, data=page, quiet=True)
        x.wait_busy(f"page {p}")
        if p % 256 == 255:
            print(f"  {p + 1} pages, {time.monotonic() - t0:.1f} s")
        if stop_after and p + 1 >= stop_after:
            # Test T7: an update interrupted before DONE. Leave configuration mode without
            # USERCODE and DONE; the next REFRESH has to fall back to the golden image.
            print(f"stopped after {p + 1} pages (--stop-after): DONE not programmed")
            print(f"status   {describe_status(x.status())}")
            x.cmd(0x26, 0x00, 0x00)
            x.cmd(0xFF, 0xFF, 0xFF, 0xFF)
            return True
    print(f"programmed {len(jed.pages)} pages in {time.monotonic() - t0:.1f} s")
    x.cmd(0xC2, 0, 0, 0, data=jed.usercode.to_bytes(4, "big"))
    x.wait_busy("USERCODE")
    ok = verify(x, jed) if do_verify else True
    if not ok:
        print("verify FAILED: DONE is not programmed; the device keeps its current SRAM image")
        x.cmd(0x26, 0x00, 0x00)
        x.cmd(0xFF, 0xFF, 0xFF, 0xFF)
        return False
    x.cmd(0x5E, 0, 0, 0)                                      # program DONE last
    x.wait_busy("DONE")
    s = x.status()
    print(f"status   {describe_status(s)}")
    x.cmd(0x26, 0x00, 0x00)                                   # disable configuration interface
    x.cmd(0xFF, 0xFF, 0xFF, 0xFF)                             # bypass
    if (s >> 13) & 1 and not x.dry:
        print("FAIL bit set")
        return False
    return True


def erase_cfg(x: Xo4Cfg):
    """Erase the configuration flash only (transparent mode, 0E 04 00 00), DONE included.

    The running image keeps running; the next REFRESH finds no valid internal image and the
    device boots the golden image from SPI flash (DUALBOOTGOLDEN=EXTERNAL in the Feature Row).
    """
    check_idcode(x, x.dry)
    x.cmd(0x74, 0x08, 0x00)
    x.cmd(0x0E, 0x04, 0x00, 0x00)
    x.wait_busy("erase", timeout=60)
    s = x.status()
    print(f"erased   operand 0x040000, status {describe_status(s)}")
    x.cmd(0x26, 0x00, 0x00)
    x.cmd(0xFF, 0xFF, 0xFF, 0xFF)
    return not ((s >> 13) & 1) or x.dry


def bus_lines(url: str):
    """Read SCL (BDBUS0) and SDA (BDBUS1, BDBUS2) with every channel B pin an input."""
    from pyftdi.ftdi import Ftdi
    f = Ftdi()
    f.open_mpsse_from_url(url, direction=0x00, initial=0x00, frequency=1e6)
    try:
        f.write_data(bytes([Ftdi.GET_BITS_LOW, Ftdi.SEND_IMMEDIATE]))
        v = f.read_data_bytes(1, attempt=10)[0]
    finally:
        f.close()
    return v & 1, (v >> 1) & 1, (v >> 2) & 1


def scan(bus):
    """Address-only write probes 0x08..0x77 (START, address + W, STOP). No data, no read:
    a read probe at the hardened configuration target is a blind read (FPGA-TN-02393 6.5)."""
    if isinstance(bus, DryRun):
        print("scan: not available in a dry run")
        return
    found = [a for a in range(0x08, 0x78) if bus.probe(a)]
    print("acknowledged:", " ".join(f"0x{a:02X}" for a in found) or "none")


def do_refresh(x, wait_ms: float, dry: bool):
    """Send REFRESH, keep the bus idle, then read USERCODE.

    Any configuration access during tREFRESH aborts the refresh and leaves the device
    unprogrammed (FPGA-IPUG-02287 Table 6.15). tREFRESH is 5.2 ms typical, 9.1 ms worst case for
    the LFMXO4-110 from internal flash (FPGA-DS-02125 Table 3.25); a fallback to the golden image
    in SPI flash adds about 0.15 s at MCCLK 2.08 MHz. The soft target also refuses all traffic
    for about 0.3 s after a REFRESH frame (i2c_cfg_core, REFRESH lockout). The default wait
    (300 ms) covers both; after it USERCODE is polled until the reloaded image answers.
    """
    try:
        x.cmd(0x79, 0x00, 0x00)
    except IOError as e:   # the target may NACK the end of the frame while the device reloads
        print(f"refresh: {e}")
    print(f"refresh sent; bus idle for {wait_ms:.0f} ms")
    if dry:
        return
    time.sleep(wait_ms / 1000.0)
    t_end = time.time() + 2.0
    while True:
        try:
            u = x.usercode()
            print(f"after refresh: USERCODE 0x{u:08X} '{u.to_bytes(4, 'big').decode('ascii', 'replace')}'")
            return
        except IOError as e:
            if time.time() > t_end:
                print(f"after refresh: no answer within 2 s ({e})")
                return
            time.sleep(0.05)


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--url", default=os.environ.get("XO4_I2C_URL", "ftdi://ftdi:2232/2"))
    ap.add_argument("--addr", type=lambda v: int(v, 0), default=0x40)
    ap.add_argument("--khz", type=float, default=100.0)
    ap.add_argument("--dry-run", action="store_true")
    ap.add_argument("--log")
    ap.add_argument("--refresh-wait", type=float, default=300.0,
                    help="ms to keep the bus idle after REFRESH (default 300)")
    sub = ap.add_subparsers(dest="op", required=True)
    for name in ("lines", "scan", "erase", "idcode", "usercode", "status", "featurerow", "refresh"):
        sub.add_parser(name)
    p = sub.add_parser("program")
    p.add_argument("--jed", required=True)
    p.add_argument("--verify", action="store_true")
    p.add_argument("--refresh", action="store_true")
    p.add_argument("--stop-after", type=int, default=0, metavar="N",
                   help="test only (T7): stop after N pages, without USERCODE and DONE")
    p = sub.add_parser("verify")
    p.add_argument("--jed", required=True)
    a = ap.parse_args()

    if not a.dry_run:
        scl, sda1, sda2 = bus_lines(a.url)
        print(f"bus lines (FTDI released): SCL={scl} SDA={sda1}/{sda2}")
        if a.op == "lines":
            return 0
        if not (scl and sda1 and sda2):
            print("error: bus not idle (a line is held low); not starting a transfer. If SCL is "
                  "held low by the FPGA, the hardened I2C target is stretching: power-cycle the board.")
            return 3
    elif a.op == "lines":
        print("lines: not available in a dry run")
        return 0
    bus = DryRun() if a.dry_run else FtdiI2c(a.url, a.khz)
    log = open(a.log, "w") if a.log else None
    x = Xo4Cfg(bus, a.addr, log, a.dry_run)
    rc = 0
    try:
        if a.op == "scan":
            scan(bus)
        elif a.op == "idcode":
            check_idcode(x, a.dry_run)
        elif a.op == "usercode":
            u = x.usercode()
            print(f"USERCODE 0x{u:08X} '{u.to_bytes(4, 'big').decode('ascii', 'replace')}'")
        elif a.op == "status":
            print("status  ", describe_status(x.status()))
        elif a.op == "featurerow":
            fr, fea = x.feature_row()
            print(f"Feature Row {fr.hex()}  FEABITS {fea.hex()}")
        elif a.op == "erase":
            rc = 0 if erase_cfg(x) else 1
        elif a.op == "refresh":
            do_refresh(x, a.refresh_wait, a.dry_run)
        elif a.op == "verify":
            jed = Jedec(a.jed)
            check_idcode(x, a.dry_run)
            x.cmd(0x74, 0x08, 0x00)
            fr_ok = compare_feature_row(x, jed)[0]   # valid only in transparent mode
            rc = 0 if (verify(x, jed) and fr_ok) else 1
            x.cmd(0x26, 0x00, 0x00)
            x.cmd(0xFF, 0xFF, 0xFF, 0xFF)
        elif a.op == "program":
            jed = Jedec(a.jed)
            rc = 0 if program(x, jed, a.verify, a.stop_after) else 1
            if rc == 0 and a.refresh:
                do_refresh(x, a.refresh_wait, a.dry_run)
        print(f"{x.count} I2C transactions to 0x{a.addr:02X}" + (" (dry run)" if a.dry_run else ""))
    finally:
        bus.close()
        if log:
            log.close()
    return rc


if __name__ == "__main__":
    sys.exit(main())
