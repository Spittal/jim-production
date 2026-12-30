#!/bin/bash
# tcsched.sh <log> <nodes> <lead secs> : read TC from first node, schedule RECORD_START at TC+lead on all nodes, watch, then stop.
log=$1; nodes=$2; lead=$3; first=${nodes%%,*}; N=5ADB74
./settest.sh tcs_read.log $first 3 WIDE r:54 r:54 >/dev/null
B=$(stat -f %B tcs_read.log)
P=$(python3 - "$B" "$lead" "$first" <<'PY'
import sys,time
B,lead,node=float(sys.argv[1]),float(sys.argv[2]),int(sys.argv[3])
L=[l for l in open('tcs_read.log') if ' RX FF03 len=30 ' in l and l.split()[9]=='%02X'%node and l.split()[13]=='54'][-1].split()
ts=float(L[0]); d=bytes(int(x,16) for x in L[4:])[12:26]; v=int.from_bytes(d[2:5],'little')
fps=25; fr=(((v>>1)&31)*3600+((v>>6)&63)*60+((v>>12)&63))*fps+((v>>18)&63)
target=fr+round((time.time()-(B+ts)+lead)*fps)
h,r=divmod(target,3600*fps); m,r=divmod(r,60*fps); s,f=divmod(r,fps)
w=1|(h<<1)|(m<<6)|(s<<12)|(f<<18)
d=bytearray(14); d[1]=0x60; d[2:5]=w.to_bytes(3,'little')
print((bytes([0xD4,0x14,0x00])+d).hex().upper(), '%02d:%02d:%02d:%02d'%(h,m,s,f), file=sys.stdout)
PY
)
set -- $P; echo "schedule RECORD_START at $2 (lead ${lead}s)"; date '+sent %H:%M:%S'
R=(); for i in $(seq 1 $((lead+8))); do R+=(r:4C); done
./settest.sh "$log" "$nodes" $((lead+12)) WIDE w:$1 "${R[@]}" w:$(python3 wr.py raw CC 0100) r:4C r:4C
