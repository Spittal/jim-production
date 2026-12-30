#!/bin/zsh
# Redraw the app icon, JimProduction/AppIcon.icon, from draw.swift and face.png, and the README's docs/icon.png.
#   scripts/icon/make.sh [folder]     also renders each appearance there with Apple's ictool
set -e
out=${1:+${1:A}}
cd "${0:A:h}/../.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
icon=JimProduction/AppIcon.icon
rm -rf $icon
swift scripts/icon/draw.swift scripts/icon $icon
render() {
  "${DEVELOPER_DIR:h}/Applications/Icon Composer.app/Contents/Executables/ictool" $icon --export-image \
    --output-file $2 --platform macOS --rendition $1 --width $3 --height $3 --scale 1 > /dev/null
}
render Default docs/icon.png 512
[[ -z $out ]] && exit
mkdir -p $out
for look in Default Dark ClearLight ClearDark TintedLight TintedDark; do
  render $look $out/$look.png 1024
done
