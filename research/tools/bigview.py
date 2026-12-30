#!/usr/bin/env python3
import sys
for l in open(sys.argv[1]):
    t = l.split()
    if len(t) > 3 and t[1] == "WRITE" and t[2] == "7FCB": print(t[0], ">>", " ".join(t[3:17]) if len(t) < 40 else " ".join(t[4:20]))
    if len(t) > 4 and t[1] == "RX" and t[3] in ("len=185", "len=175", "len=196"):
        b = bytes(int(x, 16) for x in t[4:])
        if b[:4] == b"\x88\x88\x88\x88": continue
        if b[:8] == b"AT+GATT=": b = b[8:]
        ld = b[11:-1]; print(t[0], t[2], "hdr", b[:11].hex(" "))
        for i in range(0, len(ld), 14):
            c = ld[i:i + 14]
            if any(c): print("  load[%3d] %s  %s" % (i, c.hex(" "), "".join(chr(x) if 32 <= x < 127 else "." for x in c)))
