#!/bin/zsh
# The self-check: frames, decoder, and the health verdict replayed over real capture logs.
# Then the Swift Testing unit tests. Both must pass.
set -e
source "${0:A:h}/env.sh"
scripts/build.sh
$app/Contents/MacOS/JimProduction --check "$PWD"
echo "--- unit tests"
xcodebuild -project JimProduction.xcodeproj -scheme JimProduction -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath $derived -quiet test
echo "unit tests passed"
