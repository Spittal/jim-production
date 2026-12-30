#!/bin/zsh
# Redraw the app icon, JimProduction/AppIcon.icon, from draw.swift and face.png.
#   scripts/icon/make.sh [folder]     also renders each appearance there with Apple's ictool
set -e
out=${1:+${1:A}}
cd "${0:A:h}/../.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
icon=JimProduction/AppIcon.icon
rm -rf $icon
swift scripts/icon/draw.swift scripts/icon $icon
[[ -z $out ]] && exit
mkdir -p $out
for look in Default Dark ClearLight ClearDark TintedLight TintedDark; do
  "${DEVELOPER_DIR:h}/Applications/Icon Composer.app/Contents/Executables/ictool" $icon --export-image \
    --output-file $out/$look.png --platform macOS --rendition $look --width 1024 --height 1024 --scale 1 > /dev/null
done
