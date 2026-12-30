#!/bin/bash
# settest.sh <log> <node> <secs> <match> spec...   spec: r:<hdr> (read) | w:<17-byte payload hex> (write, sent twice)
log=$1; n=$2; secs=$3; match=$4; shift 4; N=5ADB74; A=()
for s in "$@"; do
  case $s in
    r:*) f=$(python3 frame.py $N $n read:${s#r:}); A+=("write=FF02:$f@700" "write=FF02:$f@700");;
    w:*) f=$(python3 frame.py $N $n ${s#w:}); A+=("write=FF02:$f@300" "write=FF02:$f@900");;
  esac
done
rm -f "$log"; open -W -n BLEProbe.app --stdout "$PWD/$log" --stderr "$PWD/$log" --args gatt "$match" "$secs" "${A[@]}"
