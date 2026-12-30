#!/usr/bin/env python3
"""Align a card recording against a captured monitor stream and report how closely they match.
Usage: compare.py <card.wav (48k, 24-bit or 32f)> <monitor.wav (16k s16)>"""
import struct, sys, wave
import numpy as np

def read_card(path):
    raw = open(path, "rb").read()
    pos, fmt = 12, None
    while pos + 8 <= len(raw):
        cid, size = raw[pos:pos+4], struct.unpack_from("<I", raw, pos + 4)[0]
        if cid == b"fmt ": fmt = struct.unpack_from("<HHIIHH", raw, pos + 8)
        if cid == b"data":
            data = raw[pos + 8: pos + 8 + size]; break
        pos += 8 + size + (size & 1)
    tag, ch, sr, _, _, bits = fmt
    print("card: tag=%d ch=%d sr=%d bits=%d dataBytes=%d chunks_before_data_end=%d" % (tag, ch, sr, bits, len(data), pos))
    if bits == 24:
        a = np.frombuffer(data[: len(data) // 3 * 3], dtype=np.uint8).reshape(-1, 3).astype(np.int32)
        x = (a[:, 0] | (a[:, 1] << 8) | (a[:, 2] << 16)); x = np.where(x >= 1 << 23, x - (1 << 24), x) / float(1 << 23)
    elif bits == 32 and tag == 3: x = np.frombuffer(data, dtype="<f4").astype(np.float64)
    else: x = np.frombuffer(data, dtype="<i2") / 32768.0
    return x.reshape(-1, ch)[:, 0], sr

card, sr = read_card(sys.argv[1])
w = wave.open(sys.argv[2]); mon = np.frombuffer(w.readframes(w.getnframes()), dtype="<i2") / 32768.0
# 48k -> 16k: windowed-sinc low-pass at 7 kHz, then take every third sample
n = np.arange(-60, 61); h = np.sinc(n * 2 * 7000 / sr) * 2 * 7000 / sr * np.hamming(121)
c16 = np.convolve(card, h, "same")[:: sr // 16000]
print("card %.2fs rms=%.1f dBFS peak=%.1f dBFS | monitor %.2fs rms=%.1f dBFS" % (len(card) / sr, 20*np.log10(card.std()+1e-12), 20*np.log10(abs(card).max()+1e-12), len(mon) / 16000, 20*np.log10(mon.std()+1e-12)))
# cross-correlate via FFT
N = 1 << int(np.ceil(np.log2(len(c16) + len(mon))))
xc = np.fft.irfft(np.fft.rfft(c16, N) * np.conj(np.fft.rfft(mon, N)), N)
lag = int(np.argmax(np.abs(xc))); lag = lag - N if lag > N // 2 else lag
sign = np.sign(xc[lag % N])
a = c16[max(lag, 0): max(lag, 0) + len(mon) - max(-lag, 0)]; b = mon[max(-lag, 0): max(-lag, 0) + len(a)] * sign
m = min(len(a), len(b)); a, b = a[:m], b[:m]
r = np.corrcoef(a, b)[0, 1]; g = (a @ b) / (b @ b)
res = a - g * b
print("monitor starts %.3fs into the card file; polarity %+d; correlation r=%.4f; gain card/monitor=%.2f dB; residual %.1f dB below signal" % (lag / 16000, sign, r, 20*np.log10(abs(g)), 20*np.log10(a.std() / res.std())))
# drift / continuity: best lag per 1 s block
out = []
for s in range(0, m - 16000, 16000):
    A, B = a[s:s+16000], b[s:s+16000]
    k = np.correlate(A, np.pad(B, 40), "valid"); out.append((int(np.argmax(k)) - 40, round(float(np.corrcoef(A, B)[0, 1]), 3)))
print("per-second (lag samples, r):", out)
