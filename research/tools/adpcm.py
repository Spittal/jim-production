#!/usr/bin/env python3
"""Decode Deity monitor-audio packets (FF03, 185 bytes, 88 88 88 88 header) from a BLEProbe log to WAV.
Usage: adpcm.py <log> <out.wav>"""
import re, struct, sys, wave, math

STEP = [7,8,9,10,11,12,13,14,16,17,19,21,23,25,28,31,34,37,41,45,50,55,60,66,73,80,88,97,107,118,130,143,157,173,190,209,230,253,279,307,337,371,408,449,494,544,598,658,724,796,876,963,1060,1166,1282,1411,1552,1707,1878,2066,2272,2499,2749,3024,3327,3660,4026,4428,4871,5358,5894,6484,7132,7845,8630,9493,10442,11487,12635,13899,15289,16818,18500,20350,22385,24623,27086,29794,32767]
IDX = [-1,-1,-1,-1,2,4,6,8]

def decode_block(b):
    pred, idx = struct.unpack_from("<hB", b, 0)
    idx = min(max(idx, 0), 88)
    out = []
    for byte in b[4:164]:
        for code in (byte & 0xF, byte >> 4):
            step = STEP[idx]
            diff = step >> 3
            if code & 1: diff += step >> 2
            if code & 2: diff += step >> 1
            if code & 4: diff += step
            pred = max(-32768, min(32767, pred - diff if code & 8 else pred + diff))
            idx = min(max(idx + IDX[code & 7], 0), 88)
            out.append(pred)
    return out

pk = []
for line in open(sys.argv[1]):
    m = re.match(r"\s*([\d.]+) RX FF03 len=185 (.*)", line)
    if m:
        b = bytes(int(x, 16) for x in m.group(2).split())
        if b[:4] == b"\x88\x88\x88\x88":
            pk.append((float(m.group(1)), struct.unpack_from(">H", b, 4)[0], b))
seqs = [s for _, s, _ in pk]
gaps = sum(1 for a, b in zip(seqs, seqs[1:]) if (b - a) & 0xFFFF != 1)
dur = pk[-1][0] - pk[0][0] if len(pk) > 1 else 0
print("packets=%d first_seq=%d last_seq=%d seq_breaks=%d span=%.2fs rate=%.1f/s" % (len(pk), seqs[0], seqs[-1], gaps, dur, len(pk) / dur if dur else 0))
print("tail bytes 170-184 of first packets:", [p[2][170:185].hex(" ") for p in pk[:3]])
pcm = [s for _, _, b in pk for s in decode_block(b[6:170])]
rms = math.sqrt(sum(s * s for s in pcm) / len(pcm))
print("samples=%d (%.2fs @16k) rms=%.1f (%.1f dBFS) peak=%d" % (len(pcm), len(pcm) / 16000, rms, 20 * math.log10(max(rms, 1) / 32768), max(abs(s) for s in pcm)))
ivs = sorted(b[0] - a[0] for a, b in zip(pk, pk[1:]))
print("inter-arrival ms: median=%.1f p95=%.1f max=%.1f" % (ivs[len(ivs)//2]*1000, ivs[int(len(ivs)*.95)]*1000, ivs[-1]*1000))
w = wave.open(sys.argv[2], "wb"); w.setnchannels(1); w.setsampwidth(2); w.setframerate(16000)
w.writeframes(struct.pack("<%dh" % len(pcm), *pcm)); w.close()
