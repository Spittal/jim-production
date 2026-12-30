#!/bin/bash
# appsched.sh <log> <secs>: the app's planned link schedule on six direct links (same writes on each):
# audio on; every second a big-packet REC_LIVE read, every 2 s a relayed TC-1 read;
# every 20 s pause audio for a full read (RecLive1/2, General2, FileLive3), then resume.
log=$1; secs=$2; N=5ADB74
mk() { python3 -c "b=bytearray(185);b[0:3]=bytes.fromhex('$1');b[184]=sum(b[:3])&255;print(b.hex().upper())"; }
ON=$(mk A80401); OFF=$(mk A80400); B=$(python3 big.py 03 80)
TC=$(python3 frame.py $N 3 read:54); TG=$(python3 frame.py $N 3 read:3D)
ALL=1,2,4,5,6,7; R1=$(python3 frame.py $N $ALL read:4C); R2=$(python3 frame.py $N $ALL read:4D); G=$(python3 frame.py $N $ALL read:3D); F=$(python3 frame.py $N $ALL read:66)
A=("write=FF02:$(python3 net.py id $N)@600")
full() { A+=("write=7FCB:$OFF@400" "write=7FCB:$OFF@600"); for x in $R1 $R2 $G $F $TG $R1; do A+=("write=FF02:$x@250"); done; A+=("write=7FCB:$ON@500"); }
full
t=0; while ((t < secs)); do
  A+=("write=7FCB:$B@500" "write=FF02:$TC@500"); t=$((t+1))
  if ((t % 20 == 0)); then full; fi
done
A+=("write=7FCB:$OFF@400" "write=7FCB:$OFF@600")
date '+start %H:%M:%S'
rm -f "$log"; open -W -n BLEProbe.app --stdout "$PWD/$log" --stderr "$PWD/$log" --args multi $((secs+15)) A4C138D00E0C,A4C138D007EB,A4C138D00C74,A4C138D00742,A4C138D00013,A4C138D00972 "${A[@]}"
