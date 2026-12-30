#!/bin/zsh
# Build the macOS app (Debug) into .build/xcode.
set -e
source "${0:A:h}/env.sh"
[[ -d Unpleasant.xcodeproj && Unpleasant.xcodeproj -nt project.yml ]] || scripts/gen.sh
xcodebuild -project Unpleasant.xcodeproj -scheme Unpleasant -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath $derived -quiet build
