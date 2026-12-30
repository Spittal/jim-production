#!/usr/bin/env python3
"""Network-management frames (FF02).  DANGEROUS: changes which network a unit belongs to.
  net.py id <net>                       -> A0 identify
  net.py cfg <net> <mactail>:<node> ... -> A1 network config
  net.py del <net> <mactail>            -> A2 delete node"""
import sys
def cs(b): return (bytes(b) + bytes([sum(b) & 255])).hex().upper()
c, net = sys.argv[1], bytes.fromhex(sys.argv[2])
if c == "id": print(cs(b"\xA0\x06" + net))
elif c == "cfg":
    body = b"".join(bytes.fromhex(a.split(":")[0]) + bytes([int(a.split(":")[1])]) for a in sys.argv[3:])
    print(cs(bytes([0xA1, 6 + len(body)]) + net + body))
elif c == "del": print(cs(b"\xA2\x09" + net + bytes.fromhex(sys.argv[3])))
