#!/usr/bin/env python3
"""Build Deity A3 "custom data" frames for FF02. Usage: frame.py <netid hex> <node or comma list, e.g. 1,2> <payload17 hex...>
Shortcuts for payload: rec-start, rec-stop, read:<hdr hex> (e.g. read:4C)."""
import sys

def payload(spec):
    if spec == "rec-start": p = bytes([0xCC, 0x01, 0x00] + [0] * 10 + [0x40, 0, 0, 0])
    elif spec == "rec-stop": p = bytes([0xCC, 0x01, 0x00] + [0] * 14)
    elif spec.startswith("read:"): p = bytes([int(spec[5:], 16), 0xFF, 0xFF] + [0] * 14)
    else: p = bytes.fromhex(spec)
    assert len(p) == 17, len(p)
    return p + bytes([sum(p) & 0xFF])

def frame(net, node, spec):
    mask = sum(1 << (int(n) - 1) for n in str(node).split(",")).to_bytes(3, "big")
    f = bytes([0xA3, 0x1B]) + bytes.fromhex(net) + mask + payload(spec)
    return f + bytes([sum(f) & 0xFF])

if __name__ == "__main__":
    print(frame(sys.argv[1], sys.argv[2], sys.argv[3]).hex().upper())
