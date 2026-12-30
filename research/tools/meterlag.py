#!/usr/bin/env python3
"""Compare the unit's meter with its monitor audio, from an app trace that holds the audio.
Usage: meterlag.py <trace> <MIC tag, e.g. MIC5>   (session 24, finding 189)"""
import math, re, statistics as S, struct, sys
STEP=[7,8,9,10,11,12,13,14,16,17,19,21,23,25,28,31,34,37,41,45,50,55,60,66,73,80,88,97,107,118,130,143,157,173,190,209,230,253,279,307,337,371,408,449,494,544,598,658,724,796,876,963,1060,1166,1282,1411,1552,1707,1878,2066,2272,2499,2749,3024,3327,3660,4026,4428,4871,5358,5894,6484,7132,7845,8630,9493,10442,11487,12635,13899,15289,16818,18500,20350,22385,24623,27086,29794,32767]
IDX=[-1,-1,-1,-1,2,4,6,8]
def peak(b):
    pred,idx=struct.unpack_from("<hB",b,0); idx=min(idx,88); m=abs(pred)
    for byte in b[4:164]:
        for c in (byte&15,byte>>4):
            s=STEP[idx]; d=(s>>3)+(s>>2 if c&1 else 0)+(s>>1 if c&2 else 0)+(s if c&4 else 0)
            pred=max(-32768,min(32767,pred-d if c&8 else pred+d)); idx=min(max(idx+IDX[c&7],0),88); m=max(m,abs(pred))
    return 20*math.log10(max(m,1)/32768)
audio=[]; reads=[]
for l in open(sys.argv[1]):
    p=l.split()
    if len(p)<5 or p[3]!=sys.argv[2]: continue
    if p[2]=="A": audio.append((float(p[0]),peak(bytes.fromhex(p[5])[6:170])))
    elif p[2]=="W" and p[5].startswith("A30380"): asked=float(p[0])
    elif p[2]=="R" and p[5].startswith("41542B474154543DA30381"): reads.append((float(p[0]),asked,p[5]))
print(len(audio),"blocks",len(reads),"reads; median level",round(S.median(a[1] for a in audio),1))
claps=[]
for t,db in audio:
    if db>-30:
        if claps and t-claps[-1][0]<1.5: claps[-1]=(claps[-1][0],max(db,claps[-1][1]))
        else: claps.append((t,db))
def meter(h):
    l=bytes.fromhex(h)[19:]          # after "AT+GATT=", A3 03 81 and 8 zero bytes: the load
    d=l[0:3]+l[5:12]
    bits=int.from_bytes(d,"little")
    return -min(bits>>68&63,bits>>74&63)
print("loud onsets: t, peak dB, then meter readings around it as (seconds from clap: dB)")
for t,db in claps:
    print(f"{t-audio[0][0]:7.2f} {db:6.1f}  ","  ".join(f"{r[0]-t:+.2f}: {meter(r[2])}" for r in reads if -1.3<r[0]-t<2.4))
