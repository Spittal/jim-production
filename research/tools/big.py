#!/usr/bin/env python3
"""big.py <cmdbyte hex> <pktbyte hex> [loadIndex=val ...] [tf=ff]  -> 185-byte 7FCB frame hex"""
import sys
b = bytearray(185); b[0] = 0xA3; b[1] = int(sys.argv[1], 16); b[2] = int(sys.argv[2], 16)
for kv in sys.argv[3:]:
    k, v = kv.split("=")
    if k.startswith("h"): b[int(k[1:])] = int(v, 16)
    elif k == "tf": b[3:11] = bytes([int(v, 16)] * 8)
    elif k == "s": i, t = v.split(":", 1); b[11 + int(i):11 + int(i) + len(t)] = t.replace("~", " ").encode()
    else: b[11 + int(k)] = int(v, 16)
b[184] = sum(b[:184]) & 255; print(b.hex().upper())
