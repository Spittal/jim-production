#!/bin/bash
# bigrun.sh <log> <mac> <secs> "<cmd> <pkt> [k=v ...]" ...   each spec -> one 7FCB frame, 1.3 s apart
log=$1; mac=$2; secs=$3; shift 3; A=()
for spec in "$@"; do f=$(python3 big.py $spec) || exit 1; A+=("write=7FCB:$f@1300"); done
rm -f "$log"; open -W -n BLEProbe.app --stdout "$PWD/$log" --stderr "$PWD/$log" --args gatt "$mac" "$secs" "${A[@]}"
