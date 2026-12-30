#!/bin/bash
# collapse lines that differ only in running timecode
sed -E 's/date=[^ ]+ [^ ]+ //' | awk '{k=$0; sub(/^[0-9.]+ /,"",k); t=k; gsub(/tc=[0-9:]+/,"tc=*",k); if(k!=last||/ACK/){print; last=k}}'
