#!/usr/bin/env python3
"""MachXO3LF configuration over I2C: one host tool for the hardened I2C port and the soft target.

Both targets accept the same commands (FPGA-TN-02055 Table 8.3), so every operation here is the
same byte sequence for either; only --addr differs (both are 0x40 in this design, approved).

Transport: FT2232H channel B on the MachXO3-9400 Development Board (FPGA-EB-02004). FTDI_SCL is
BCBUS0 and FTDI_SDA is BCBUS2, connected to the global I2C bus SCL0/SDA0 only when jumper JP10 is
installed. pyftdi's I2C controller uses ADBUS0..2, so this tool bit-bangs the high byte with MPSSE
SET_BITS_HIGH / GET_BITS_HIGH, open drain (a line is released for 1, driven low for 0). The
bit-bang class is taken from rd1046_xo3l_validation/scripts/xo3_i2c.py. Clock stretching is not
supported (neither target stretches).

Commands
  scan                          address probe 0x08..0x77 (read one byte with NACK; writes nothing)
  idcode | usercode | status    read-only queries
  featurerow                    read the Feature Row and FEABITS (read-only)
  program --jed F [--verify] [--refresh] [--write-feature-row]
                                transparent-mode update of the configuration flash from a JEDEC file
  verify  --jed F               read back the configuration flash and compare (read-only)
  refresh                       send REFRESH (0x79): the device reloads from its flash

Options: --addr (default 0x40), --url (default $XO3_I2C_URL or ftdi://ftdi:2232/2), --khz
(default 100), --dry-run (print the transactions instead of using the bus), --log FILE.

Procedure choices that keep the two targets identical (see Readme.md, "Host programming tool"):
  * Transparent mode only (0x74 08 00); the soft target cannot use offline mode.
  * Flash read-back uses single-page reads (Set Address 0xB4, then 0x73 00 00 01 + 16 bytes),
    because multi-page reads return extra undefined and dummy bytes on the hardened I2C port
    but not on the WISHBONE interface (FPGA-TN-02055 Section 8.6, Figure 8.8).
  * Busy is polled with 0xF0 (bit 7); no fixed delays.
  * The Feature Row is read and compared, and written only with --write-feature-row
    (the Lattice I2C embedded flow never writes it; its bit order is still to be confirmed on
    hardware, see docs/development_notes.md).
"""
import argparse
import os
import re
import sys
import time

IDCODE_XO3LF_9400 = 0x612BE043
SCL = 0x01  # BCBUS0
SDA = 0x04  # BCBUS2


# ----------------------------------------------------------------------------------------------
# Transports
# ----------------------------------------------------------------------------------------------
class BitBangI2c:
    """Open-drain I2C on the FT2232H high byte (BCBUS0 = SCL, BCBUS2 = SDA)."""

    def __init__(self, url: str, khz: float):
        from pyftdi.ftdi import Ftdi  # imported here so --dry-run works without pyftdi
        self.F = Ftdi
        self.ftdi = Ftdi()
        self.ftdi.open_mpsse_from_url(url, direction=0x00, initial=0x00, frequency=1e6)
        self.ftdi.write_data(bytes([Ftdi.SET_BITS_HIGH, 0x00, 0x00]))  # release both lines
        self.q = max(1, int(round(1000.0 / khz / 4)))  # quarter period in 1 MHz MPSSE clocks
        self.cmd = bytearray()
        self.nread = 0

    def _set(self, scl: int, sda: int):
        drive = (0 if scl else SCL) | (0 if sda else SDA)
        self.cmd += bytes([self.F.SET_BITS_HIGH, 0x00, drive])
        n = self.q - 1
        while n >= 0:
            k = min(n, 7)
            self.cmd += bytes([self.F.CLK_BITS_NO_DATA, k])
            n -= k + 1

    def _sample(self):
        self.cmd += bytes([self.F.GET_BITS_HIGH])
        self.nread += 1

    def _flush(self) -> bytes:
        self.cmd += bytes([self.F.SEND_IMMEDIATE])
        self.ftdi.write_data(bytes(self.cmd))
        data = self.ftdi.read_data_bytes(self.nread, attempt=50) if self.nread else b""
        if len(data) != self.nread:
            raise IOError(f"expected {self.nread} bytes from MPSSE, got {len(data)}")
        self.cmd.clear()
        self.nread = 0
        return bytes(data)

    def _start(self):
        self._set(1, 1); self._set(1, 0); self._set(0, 0)

    def _rstart(self):
        self._set(0, 1); self._set(1, 1); self._set(1, 0); self._set(0, 0)

    def _stop(self):
        self._set(0, 0); self._set(1, 0); self._set(1, 1)

    def _wbyte(self, b: int):
        for i in range(7, -1, -1):
            bit = (b >> i) & 1
            self._set(0, bit); self._set(1, bit); self._set(1, bit); self._set(0, bit)
        self._set(0, 1); self._set(1, 1); self._sample(); self._set(1, 1); self._set(0, 1)

    def _rbyte(self, ack: bool):
        for _ in range(8):
            self._set(0, 1); self._set(1, 1); self._sample(); self._set(1, 1); self._set(0, 1)
        a = 0 if ack else 1
        self._set(0, a); self._set(1, a); self._set(1, a); self._set(0, a); self._set(0, 1)

    def transfer(self, addr: int, wr: bytes, nrd: int = 0):
        """START addr+W wr... [Sr addr+R rd...] STOP. Returns (acks, data)."""
        self._start()
        self._wbyte(addr << 1)
        for b in wr:
            self._wbyte(b)
        if nrd:
            self._rstart()
            self._wbyte((addr << 1) | 1)
            for i in range(nrd):
                self._rbyte(ack=i < nrd - 1)
        self._stop()
        s = self._flush()
        nack = 1 + len(wr) + (1 if nrd else 0)
        acks = [not (x & SDA) for x in s[:nack]]
        bits = s[nack:]
        data = bytes(
            sum(((1 if bits[8 * i + j] & SDA else 0) << (7 - j)) for j in range(8)) for i in range(nrd)
        )
        return acks, data

    def close(self):
        try:
            self.ftdi.write_data(bytes([self.F.SET_BITS_HIGH, 0x00, 0x00]))
        finally:
            self.ftdi.close()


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
# Configuration commands (FPGA-TN-02055 Table 8.3)
# ----------------------------------------------------------------------------------------------
class Xo3Cfg:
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
    return (f"0x{s:08X} (DONE={s >> 8 & 1}, enabled={s >> 9 & 1}, busy={s >> 12 & 1}, "
            f"fail={s >> 13 & 1})")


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
    def bits_to_bytes(bits):
        return bytes(int(bits[i:i + 8], 2) for i in range(0, len(bits), 8))


# ----------------------------------------------------------------------------------------------
# Operations
# ----------------------------------------------------------------------------------------------
def check_idcode(x: Xo3Cfg, dry):
    idc = x.idcode()  # also flushes the receive FIFO after power-up (TN-02055 Section 5.5)
    print(f"IDCODE   0x{idc:08X}")
    if not dry and idc != IDCODE_XO3LF_9400:
        raise RuntimeError(f"unexpected IDCODE 0x{idc:08X} (expected 0x{IDCODE_XO3LF_9400:08X})")


def compare_feature_row(x: Xo3Cfg, jed: Jedec):
    fr, fea = x.feature_row()
    exp_fr, exp_fea = Jedec.bits_to_bytes(jed.fr_bits), Jedec.bits_to_bytes(jed.fea_bits)
    same = fr == exp_fr and fea == exp_fea
    print(f"Feature Row device {fr.hex()} / FEABITS {fea.hex()}; "
          f"JEDEC {exp_fr.hex()} / {exp_fea.hex()} -> {'same' if same else 'DIFFERENT'}")
    return same, exp_fr, exp_fea


def verify(x: Xo3Cfg, jed: Jedec):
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


def program(x: Xo3Cfg, jed: Jedec, do_verify: bool, write_fr: bool):
    print(f"JEDEC    {jed.device}, {len(jed.pages)} configuration pages, "
          f"USERCODE 0x{jed.usercode:08X}")
    check_idcode(x, x.dry)
    x.cmd(0x74, 0x08, 0x00)                                   # enable, transparent, flash
    same, exp_fr, exp_fea = compare_feature_row(x, jed)
    if write_fr and not same:
        erase = 0x06                                          # CFG + Feature Row
    else:
        erase = 0x04                                          # CFG only
        if not same:
            print("note: Feature Row differs from the JEDEC file and is NOT written "
                  "(use --write-feature-row)")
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
    print(f"programmed {len(jed.pages)} pages in {time.monotonic() - t0:.1f} s")
    x.cmd(0xC2, 0, 0, 0, data=jed.usercode.to_bytes(4, "big"))
    x.wait_busy("USERCODE")
    if erase & 0x02:
        x.cmd(0xE4, 0, 0, 0, data=exp_fr); x.wait_busy("Feature Row")
        x.cmd(0xF8, 0, 0, 0, data=exp_fea); x.wait_busy("FEABITS")
        print("Feature Row and FEABITS written")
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


def scan(bus):
    """Address-only probe: START, addr+R, read one byte with NACK, STOP. Writes nothing."""
    if isinstance(bus, DryRun):
        print("scan: not available in a dry run")
        return
    found = []
    for a in range(0x08, 0x78):
        bus._start(); bus._wbyte((a << 1) | 1); bus._set(0, 1)
        s = bus._flush()
        if not (s[0] & SDA):
            bus._rbyte(ack=False)
        bus._stop(); bus._flush()
        if not (s[0] & SDA):
            found.append(a)
    print("acknowledged:", " ".join(f"0x{a:02X}" for a in found) or "none")


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--url", default=os.environ.get("XO3_I2C_URL", "ftdi://ftdi:2232/2"))
    ap.add_argument("--addr", type=lambda v: int(v, 0), default=0x40)
    ap.add_argument("--khz", type=float, default=100.0)
    ap.add_argument("--dry-run", action="store_true")
    ap.add_argument("--log")
    sub = ap.add_subparsers(dest="op", required=True)
    for name in ("scan", "idcode", "usercode", "status", "featurerow", "refresh"):
        sub.add_parser(name)
    p = sub.add_parser("program")
    p.add_argument("--jed", required=True)
    p.add_argument("--verify", action="store_true")
    p.add_argument("--refresh", action="store_true")
    p.add_argument("--write-feature-row", action="store_true")
    p = sub.add_parser("verify")
    p.add_argument("--jed", required=True)
    a = ap.parse_args()

    bus = DryRun() if a.dry_run else BitBangI2c(a.url, a.khz)
    log = open(a.log, "w") if a.log else None
    x = Xo3Cfg(bus, a.addr, log, a.dry_run)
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
        elif a.op == "refresh":
            try:
                x.cmd(0x79, 0x00, 0x00)
            except IOError as e:   # the target may disappear while the device reloads
                print(f"refresh sent ({e})")
            print("refresh sent")
        elif a.op == "verify":
            jed = Jedec(a.jed)
            check_idcode(x, a.dry_run)
            x.cmd(0x74, 0x08, 0x00)
            rc = 0 if verify(x, jed) else 1
            x.cmd(0x26, 0x00, 0x00)
            x.cmd(0xFF, 0xFF, 0xFF, 0xFF)
        elif a.op == "program":
            jed = Jedec(a.jed)
            rc = 0 if program(x, jed, a.verify, a.write_feature_row) else 1
            if rc == 0 and a.refresh:
                try:
                    x.cmd(0x79, 0x00, 0x00)
                except IOError as e:
                    print(f"refresh: {e}")
                print("refresh sent")
        print(f"{x.count} I2C transactions to 0x{a.addr:02X}" + (" (dry run)" if a.dry_run else ""))
    finally:
        bus.close()
        if log:
            log.close()
    return rc


if __name__ == "__main__":
    sys.exit(main())
