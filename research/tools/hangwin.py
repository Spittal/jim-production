#!/usr/bin/env python3
"""hangwin.py TRACE MACTAIL4 [seconds_before=10] [seconds_after=5]
Around the last reply from one unit in an app trace (--trace): its replies, every frame
written to any link, link events and that unit's adverts. For the hang hunt (session 19).
Replies are B5 frames: byte 5 node, bytes 6-8 the MAC tail."""
import sys, re
path, tail = sys.argv[1], sys.argv[2].upper()
before = float(sys.argv[3]) if len(sys.argv) > 3 else 10
after = float(sys.argv[4]) if len(sys.argv) > 4 else 5
rows = []
for line in open(path, errors='ignore'):
    p = line.split(' ', 4)
    if len(p) < 4 or line.startswith('#'): continue
    rows.append((float(p[0]), p[1], p[2], p[3], p[4].rstrip() if len(p) > 4 else ''))
def mine(r):
    t, wall, kind, who, rest = r
    if kind == 'R':
        h = rest.split(' ')[-1]
        return h.startswith('B5') and h[13:18].upper() == tail[1:] if len(tail) == 4 and False else (h.startswith('B5') and h[12:18].upper().endswith(tail))
    return False
last = max((r[0] for r in rows if mine(r)), default=None)
if last is None: sys.exit("no reply from %s in the trace" % tail)
print("last reply from %s at %s" % (tail, next(r[1] for r in rows if r[0] == last)))
heard = {}
for r in rows:
    t, wall, kind, who, rest = r
    if not (last - before <= t <= last + after): continue
    if kind == 'R':
        if mine(r):
            h = rest.split(' ')[-1]
            print("%s %+6.2f  REPLY  via %-6s hdr %s %s" % (wall, t - last, who, h[18:20], h))
        continue
    if kind == 'A': continue
    if kind == 'V' and not who.upper().endswith(tail): continue
    print("%s %+6.2f  %s %-6s %s" % (wall, t - last, kind, who, rest[:120]))
