#!/bin/zsh
# Build and run the macOS app. Arguments pass through, e.g.
#   scripts/run.sh --replay research/tools/demo1.log        drive the UI from a capture log, no Bluetooth
#   scripts/run.sh --replay research/tools/fail1.log --speed 4
set -e
source "${0:A:h}/env.sh"
scripts/build.sh
exec $app/Contents/MacOS/JimProduction "$@"
