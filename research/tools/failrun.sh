#!/bin/bash
# failrun.sh <log> <secs> [rec]   entry = MIC 13 direct link; polls MIC 14 (node 1) once a second.
# With "rec", starts a recording on MIC 14 first (sent twice).
log=$1; secs=$2; N=5ADB74; A=("write=FF02:$(python3 net.py id $N)@800")
if [ "$3" = rec ]; then f=$(python3 frame.py $N 1 rec-start); A+=("write=FF02:$f@300" "write=FF02:$f@700"); fi
P=$(python3 frame.py $N 1 read:7C)
for ((i=0; i<secs; i++)); do A+=("write=FF02:$P@1000"); done
date '+start %H:%M:%S'
rm -f "$log"; open -W -n BLEProbe.app --stdout "$PWD/$log" --stderr "$PWD/$log" --args gatt A4C138D007EB $((secs+5)) "${A[@]}"
