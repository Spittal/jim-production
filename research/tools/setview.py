#!/usr/bin/env python3
import re, sys
node = int(sys.argv[2]); last = {}
for l in open(sys.argv[1]):
    m = re.match(r"\s*([\d.]+) RX FF03 len=30 (.*)", l)
    if m:
        b = bytes(int(x, 16) for x in m.group(2).split())
        if b[5] != node: continue
        p = b[9:29]; d = p[3:17]; h = p[0]; t = m.group(1); err = int.from_bytes(p[17:19], 'big'); k = h & 0x7F
        if k == 0x3C:
            v = int.from_bytes(d, 'little') >> 46
            s = "General  date=20%02d-%02d-%02d %02d:%02d:%02d lang=%d standby=%d" % (v & 255, (v >> 8) & 15, (v >> 12) & 31, (v >> 17) & 31, (v >> 22) & 63, (v >> 28) & 63, d[5] & 7, d[10] & 15)
        elif k == 0x3D:
            x = int.from_bytes(d[7:10], 'little'); s = "General2 name=%r battType=%d tcSync=%d fps=%d fpsExt=%d search=%d" % (d[0:7].decode('ascii', 'replace'), d[10] >> 5, (x >> 20) & 15, (d[10] >> 1) & 15, d[11] & 7, d[10] & 1)
        elif k == 0x4D: s = "RecLive2 gainL=%d mon=%d gainR=%d sr=%d bits=%d ch=%d mute=%d sd=%d raw=%s" % ((d[5] & 127) * (-1 if d[5] & 128 else 1), d[6], d[7], d[0] & 15, d[0] >> 4, d[1] >> 4, d[4] & 3, d[8] >> 7, d.hex(' '))
        elif k == 0x4C:
            v = int.from_bytes(d, 'little'); s = "RecLive1 tc=%02d:%02d:%02d:%02d status=%d elapsed=%d colour=%d recMode=%d in=%d out=%d" % ((v >> 1) & 31, (v >> 6) & 63, (v >> 12) & 63, (v >> 18) & 63, (v >> 86) & 7, ((v >> 24) & 1023) * 3600 + ((v >> 34) & 63) * 60 + ((v >> 40) & 63), (d[11] >> 2) & 7, (d[11] >> 5) & 3, d[12] & 7, (d[12] >> 4) & 7)
        elif k == 0x54:
            v = int.from_bytes(d[2:5], 'little'); s = "TcLive tc=%02d:%02d:%02d:%02d fps=%d mode=%d out=%d cmd=%d level=%d fpsExt=%d ub=%s b13=%02x" % ((v >> 1) & 31, (v >> 6) & 63, (v >> 12) & 63, (v >> 18) & 63, d[0] & 15, d[0] >> 4, d[1] & 15, d[1] >> 4, d[5], d[6], d[9:13].hex(), d[13])
        else: s = "hdr%02X %s" % (h, p.hex(" "))
        tag = ("ACK " if h & 0x80 else "    ") + s + (" ERR=%d" % err if err else "")
        if last.get(h) != tag or h & 0x80: print(t, tag); last[h] = tag
    m = re.match(r"\s*([\d.]+) WRITE FF02 .*?A3 1B .. .. .. .. .. .. ([B-D]\w .. .. .*) .. ..$", l)
    if m: print(m.group(1), ">> write", m.group(2)[:60])
