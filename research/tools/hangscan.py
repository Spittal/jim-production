#!/usr/bin/env python3
"""hangscan.py TRACE...  Every stretch of 6 s or more in which one recorder sent no reply while at
least half of the others did, from app traces (--trace). Prints the unit (MAC tail), when it went
quiet (wall clock), how long, and whether it answered again before the trace ended.
Reply frames are B5: byte 5 node, bytes 6-8 MAC tail (session 19)."""
import sys, collections, json, os
GAP = 6.0
# Link names to MAC tails, for the 185-byte status replies, which carry no address: they come
# on 7FCB, or on FF03 behind "AT+GATT=" while the unit streams (findings 48, 118).
lib = json.load(open(os.path.expanduser("~/Library/Application Support/unpleasant-production/Devices.json")))
tail_of = {d["name"].replace(" ", ""): d["mac"][-4:] for d in lib["devices"]}
for path in sys.argv[1:]:
    times = collections.defaultdict(list)   # tail -> [(t, wall)]
    end = None
    for line in open(path, errors='ignore'):
        p = line.split(' ')
        if len(p) < 5 or line.startswith('#'): continue
        t = float(p[0]); end = t
        if p[2] != 'R': continue
        h = p[-1].strip()
        if h.startswith('A30381') or h.startswith('41542B47415454 3DA30381'.replace(' ', '')):
            if p[3] in tail_of: times[tail_of[p[3]]].append((t, p[1]))
            continue
        if not h.startswith('B5') or len(h) < 20: continue
        times[h[14:18]].append((t, p[1]))   # last two bytes of the MAC tail
    units = sorted(times)
    found = 0
    # A recorder that never replied in the whole trace has no stretch to measure: name it.
    if end is not None:
        for name, tail in sorted(tail_of.items()):
            if name.startswith('MIC') and tail[-4:] not in times:
                found += 1
                print("%s  %s (%s) sent no reply in the whole trace" % (path.split('/')[-1], tail, name))
    for u in units:
        ts = [x[0] for x in times[u]]
        # stretches between consecutive replies, and from the last reply to the end of the trace
        spans = [(ts[i], ts[i + 1], times[u][i][1], True) for i in range(len(ts) - 1)]
        if end is not None and ts: spans.append((ts[-1], end, times[u][-1][1], False))
        for a, b, wall, back in spans:
            if b - a < GAP: continue
            others = [o for o in units if o != u]
            live = sum(1 for o in others if any(a + 1 < x[0] < b - 1 for x in times[o]))
            if live * 2 < len(others): continue
            found += 1
            print("%s  %s quiet from %s for %.1f s%s (%d of %d others answered meanwhile)" % (
                path.split('/')[-1], u, wall, b - a, "" if back else ", to the end of the trace", live, len(others)))
    if not found: print("%s  none" % path.split('/')[-1])
