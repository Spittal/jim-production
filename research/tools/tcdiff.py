#!/usr/bin/env python3
"""Estimate timecode offsets between nodes from a BLEProbe log. Usage: tcdiff.py <log> [fps] [from_s] [to_s]
For each reply: offset = device timecode (s) - arrival time (s). Bluetooth delay only ever lowers it,
so the maximum per node is the best estimate; differences between nodes' maxima are their TC offsets."""
import re, sys
fps = float(sys.argv[2]) if len(sys.argv) > 2 else 24
lo = float(sys.argv[3]) if len(sys.argv) > 3 else 0
hi = float(sys.argv[4]) if len(sys.argv) > 4 else 1e9
best, n, acks = {}, {}, []
for line in open(sys.argv[1]):
    m = re.match(r"\s*([\d.]+) RX FF03 len=30 (.*)", line)
    if not m: continue
    t = float(m.group(1)); b = bytes(int(x, 16) for x in m.group(2).split())
    node, p = b[5], b[9:29]; d = p[3:17]
    if p[0] == 0xD4: acks.append((t, node, d[1] >> 4)); continue
    if not lo <= t <= hi: continue
    if p[0] == 0x4C: v = int.from_bytes(d[0:3], "little")
    elif p[0] == 0x54: v = int.from_bytes(d[2:5], "little")
    else: continue
    tc = ((v >> 1) & 31) * 3600 + ((v >> 6) & 63) * 60 + ((v >> 12) & 63) + ((v >> 18) & 63) / fps
    off = tc - t
    n[node] = n.get(node, 0) + 1
    if node not in best or off > best[node][0]: best[node] = (off, t)
print("acks (time node cmd):", acks)
ref = min(best) if best else None
for node in sorted(best):
    d = best[node][0] - best[ref][0]
    print("node%d samples=%d offset_vs_node%d = %+.3f s (%+.1f frames @%g)" % (node, n[node], ref, d, d * fps, fps))
