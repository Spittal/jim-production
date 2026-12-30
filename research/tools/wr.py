#!/usr/bin/env python3
"""Build Deity write payloads (17 bytes hex) for frame.py.
  wr.py date [+secs]      -> GENERAL/0 date-time = now (+secs)
  wr.py name "MIC 9"      -> GENERAL/1 device name (7 chars, space padded)
  wr.py raw <hdr> <mask> <byteIndex>=<val> ...   (hex values)"""
import sys, time
def out(h, mask, d): print((bytes([h]) + mask.to_bytes(2, "big") + bytes(d)).hex().upper())
c = sys.argv[1]
if c == "date":
    t = time.localtime(time.time() + (float(sys.argv[2]) if len(sys.argv) > 2 else 0))
    v = ((t.tm_year - 2000) | (t.tm_mon << 8) | (t.tm_mday << 12) | (t.tm_hour << 17) | (t.tm_min << 22) | (t.tm_sec << 28)) << 46
    out(0xBC, 0x0800, v.to_bytes(14, "little"))
elif c == "name":
    d = bytearray(14); d[0:7] = sys.argv[2].ljust(7)[:7].encode(); out(0xBD, 0x8000, d)
else:
    d = bytearray(14)
    for kv in sys.argv[4:]:
        k, v = kv.split("="); d[int(k)] = int(v, 16)
    out(int(sys.argv[2], 16), int(sys.argv[3], 16), d)
