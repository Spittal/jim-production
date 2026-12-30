#!/usr/bin/env python3
"""Decode BLEProbe gatt logs of Deity B5 notifications (FF03) into readable status lines.

Usage: decode.py <logfile> [--all]
Without --all, consecutive identical decoded lines (ignoring timecode and meters) are collapsed.
Layouts come from docs/protocol/02-pr2-recorder.md and were confirmed against a real PR-2.
"""
import re
import sys

STATUS = ["STOP", "REC", "REC_PAUSE", "PLAY", "PLAY_PAUSE", "PLAY_STOP", "BACK", "PLAY_1"]
REC_MODE = ["Always", "Manual", "SyncRec", "?"]
BATT_TYPE = ["Deity", "Alkaline", "Lithium", "NiMH", "?", "?", "?", "?"]
SYNC = ["OFF", "AUTO", "ONCE", "FREE", "RECRUN_START", "RECRUN_END"]


def bits(data, start, length):
    """Little-endian bit field across a byte string."""
    v = int.from_bytes(data, "little")
    return (v >> start) & ((1 << length) - 1)


def rec_live1(d):
    tc = "%02d:%02d:%02d:%02d" % (bits(d, 1, 5), bits(d, 6, 6), bits(d, 12, 6), bits(d, 18, 6))
    el = "%03d:%02d:%02d" % (bits(d, 24, 10), bits(d, 34, 6), bits(d, 40, 6))
    av = "%03d:%02d:%02d" % (bits(d, 46, 10), bits(d, 56, 6), bits(d, 62, 6))
    pl, pr, voice = bits(d, 68, 6), bits(d, 74, 6), bits(d, 80, 6)
    st = STATUS[bits(d, 86, 3)]
    stable = "status=%s elapsed=%s remain=%s mode=%s" % (st, el, av, REC_MODE[bits(d, 93, 2)])
    return stable, "tc=%s peakL=-%d peakR=-%d voice=%d" % (tc, pl, pr, voice)


def general_live2(d):
    name = d[0:7].decode("ascii", "replace")
    v = int.from_bytes(d[7:10], "little")
    return ("name='%s' batt=%d/5 charging=%d battTime=%dh%02dm rssi=%d sync=%s battType=%s fpsIdx=%d search=%d" % (
        name, (v >> 12) & 7, (v >> 15) & 1, v & 63, (v >> 6) & 63, (v >> 16) & 7,
        SYNC[(v >> 20) & 15] if ((v >> 20) & 15) < len(SYNC) else "?",
        BATT_TYPE[d[10] >> 5], (d[10] >> 1) & 15, d[10] & 1), "")


def file_live3(d):
    free = int.from_bytes(d[0:3], "little")
    card = "NO CARD" if free == 0xFFFFFF else "%d MB (%.2f GB)" % (free, free / 1024)
    return ("free=%s files=%d index=%d" % (card, int.from_bytes(d[3:5], "little"), int.from_bytes(d[5:7], "little")), "")


def text(d):
    return ("'%s'" % d.split(b"\0")[0].decode("ascii", "replace"), "")


FPS = ["?0", "23.98", "24", "25", "29.97", "29.97DF", "30", "?7", "?8", "?9", "?10", "?11", "?12", "?13", "?14", "?15"]


def tc_live(d):
    v = int.from_bytes(d[2:5], "little")
    tc = "%02d:%02d:%02d:%02d" % ((v >> 1) & 31, (v >> 6) & 63, (v >> 12) & 63, (v >> 18) & 63)
    b = int.from_bytes(d[7:9], "little")
    stable = "fpsIdx=%d syncMode=%d outMode=%d syncCmd=%d level=%d recrun=%d batt=%d/5 charging=%d battTime=%dh%02dm ub=%s sig=%d" % (
        d[0] & 15, d[0] >> 4, d[1] & 15, d[1] >> 4, int.from_bytes(d[5:6], "little", signed=True), d[6] >> 3,
        b & 7, (b >> 3) & 1, (b >> 4) & 63, (b >> 10) & 63, d[9:13].hex(":"), d[13] & 3)
    return stable, "tc=" + tc


DECODERS = {0x54: ("TcLive", tc_live), 0x7C: ("ALL", lambda d: (d.hex(" "), "")), 0x4C: ("RecLive1", rec_live1), 0x3D: ("General2", general_live2), 0x66: ("FileLive3", file_live3),
            0x64: ("FileName", lambda d: text(d[0:12])), 0x65: ("Folder", lambda d: text(d[0:14]))}

show_all = "--all" in sys.argv
last = {}
for line in open(sys.argv[1]):
    m = re.match(r"\s*([\d.]+) RX FF03 len=(\d+) (.*)", line)
    if not m:
        if "RX" not in line and line.strip():
            print(line.rstrip()[:160])
        continue
    b = bytes(int(x, 16) for x in m.group(3).split())
    if b[0] != 0xB5 or len(b) < 29:
        print(m.group(1), "OTHER", b.hex(" "))
        continue
    node, p = b[5], b[9:29]
    hdr, err = p[0], int.from_bytes(p[17:19], "big")
    ok = ((sum(p[:19]) + p[0]) & 0xFF) == p[19]  # observed: sum of the 19 bytes plus the header byte again
    name, fn = DECODERS.get(hdr & 0x7F, (None, None))
    write_ack = " WRITE-ACK" if hdr & 0x80 else ""
    if fn is None:
        stable, extra, name = p[1:17].hex(" "), "", "hdr=%02X" % hdr
    else:
        stable, extra = fn(p[3:17])
    key = (node, hdr)
    sig = (stable, err, ok)
    if show_all or last.get(key) != sig:
        last[key] = sig
        print("%8s node%d %-9s%s err=%d %s %s %s" % (m.group(1), node, name, write_ack, err, stable, extra, "" if ok else "BAD-CHECKSUM"))
