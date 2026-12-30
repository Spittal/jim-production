#!/bin/zsh
# Build the macOS app (Debug) into .build/xcode.
set -e
source "${0:A:h}/env.sh"
[[ -d JimProduction.xcodeproj && JimProduction.xcodeproj -nt project.yml ]] || scripts/gen.sh
xcodebuild -project JimProduction.xcodeproj -scheme JimProduction -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath $derived -quiet build
