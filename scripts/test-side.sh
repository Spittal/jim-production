#!/bin/zsh
# The same checks as check.sh in a build of its own, for while the app is open from .build/xcode.
# Fails if any test does, and says which.
source "${0:A:h}/env.sh"
log=$(mktemp)
scripts/gen.sh > /dev/null
xcodebuild -project JimProduction.xcodeproj -scheme JimProduction -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath .build/side test > $log 2>&1
result=$?
grep -E "(warning|error): |✘ .*(recorded|failed)|↳|Test run with" $log | grep -v appintents | cut -c1-${WIDTH:-600} | awk '!seen[$0]++'
[[ $result == 0 ]] || { echo "UNIT TESTS FAILED (full output: $log)"; exit 1 }
.build/side/Build/Products/Debug/JimProduction.app/Contents/MacOS/JimProduction --check "$PWD" | grep -E "FAIL|passed|failed"
exit ${pipestatus[1]}
