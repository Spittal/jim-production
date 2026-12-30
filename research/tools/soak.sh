#!/bin/bash
# soak.sh <log> <cycles> [minutes per cycle]  six recorders record + stream; status/battery reads between cycles
log=$1; cycles=$2; mins=${3:-10}; N=5ADB74
mk() { python3 -c "b=bytearray(185);b[0:3]=bytes.fromhex('$1');b[184]=sum(b[:3])&255;print(b.hex().upper())"; }
ON=$(mk A80401); OFF=$(mk A80400)
P=$(python3 frame.py $N 1,2,3,4,5,6,7 read:7C); G=$(python3 frame.py $N 1,2,4,5,6,7 read:3D)
S=$(python3 frame.py $N 1,2,4,5,6,7 rec-start); T=$(python3 frame.py $N 1,2,4,5,6,7 rec-stop); ID=$(python3 net.py id $N)
A=("write=FF02:$ID@800")
addreads() { for i in 1 2 3 4 5 6; do A+=("write=FF02:$P@700" "write=FF02:$G@300"); done; }
addreads; A+=("write=FF02:$S@300" "write=FF02:$S@1500")
for ((c=0; c<cycles; c++)); do A+=("write=7FCB:$ON@$((mins*60000))" "write=7FCB:$OFF@400" "write=7FCB:$OFF@1500"); addreads; done
A+=("write=FF02:$T@300" "write=FF02:$T@1500"); addreads
secs=$((cycles*(mins*60+14)+40))
date '+start %H:%M:%S'; echo "${#A[@]} writes, ${secs}s"
rm -f "$log"; open -W -n BLEProbe.app --stdout "$PWD/$log" --stderr "$PWD/$log" --args multi $secs A4C138D00E0C,A4C138D007EB,A4C138D00C74,A4C138D00742,A4C138D00013,A4C138D00972 "${A[@]}"
