#!/bin/zsh
# Build a release and, with --publish, put it on GitHub.
#   scripts/release.sh 0.1.0             # check, build, .build/release/jim-production-0.1.0.dmg, test what's in it
#   scripts/release.sh 0.1.0 --publish   # the same, then tag v0.1.0, push, GitHub release
# --publish needs a clean tree on main and `gh` logged in. The app is ad-hoc signed and not notarized (no
# Apple developer account), so macOS warns on first open; the notes written here say how to get past it.
set -e
source "${0:A:h}/env.sh"
version=$1 tag=v$1
[[ $version =~ '^[0-9]+\.[0-9]+\.[0-9]+$' ]] || { echo "Usage: scripts/release.sh 0.1.0 [--publish]"; exit 1 }
if [[ $2 == --publish ]]; then
  [[ $(git branch --show-current) == main ]] || { echo "Not on main."; exit 1 }
  [[ -z $(git status --porcelain) ]] || { echo "Uncommitted changes."; exit 1 }
  [[ -z $(git tag -l $tag) ]] || { echo "Tag $tag already exists."; exit 1 }
  gh auth status > /dev/null
fi
dir=$PWD/.build/release dmg=$PWD/.build/release/jim-production-$version.dmg
mkdir -p $dir

echo "=== Checks"
scripts/gen.sh
scripts/check.sh > $dir/check.log 2>&1 || { tail -30 $dir/check.log; exit 1 }
tail -1 $dir/check.log

echo "=== Release build"
xcodebuild -project JimProduction.xcodeproj -scheme JimProduction -configuration Release \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath $dir/derived -quiet \
  ARCHS=arm64 MARKETING_VERSION=$version CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO \
  DEPLOYMENT_POSTPROCESSING=YES STRIP_INSTALLED_PRODUCT=YES build

echo "=== Disk image"
tmp=$(mktemp -d)
mount=$tmp/mount
trap 'hdiutil detach -quiet $mount 2> /dev/null || true; rm -rf $tmp' EXIT
mkdir $tmp/stage $mount
cp -R $dir/derived/Build/Products/Release/JimProduction.app "$tmp/stage/Jim Production.app"
ln -s /Applications $tmp/stage/Applications
rm -f $dmg
hdiutil create -volname "Jim Production $version" -srcfolder $tmp/stage -fs HFS+ -format ULMO $dmg > /dev/null

echo "=== Test the app in the disk image"
hdiutil attach -quiet -readonly -nobrowse -mountpoint $mount $dmg
packed="$mount/Jim Production.app"
codesign --verify --deep --strict $packed
says=$(plutil -extract CFBundleShortVersionString raw $packed/Contents/Info.plist)
[[ $says == $version ]] || { echo "The app says it is version $says."; exit 1 }
$packed/Contents/MacOS/JimProduction --check $PWD | grep -E 'FAIL|SKIPPED|passed|failed'
sha=$(shasum -a 256 $dmg | cut -d' ' -f1)
echo "Built $dmg ($(du -h $dmg | cut -f1 | tr -d ' '))"
[[ $2 == --publish ]] || exit 0

echo "=== Publish"
cat > $tmp/notes.md <<NOTES
Needs an Apple Silicon Mac on macOS 26 or later.

1. Download \`jim-production-$version.dmg\`, open it, and drag **Jim Production** into **Applications**.
2. Open it. macOS says it can't verify the app, because it isn't signed with an Apple developer account. Click **Done**.
3. Open **System Settings › Privacy & Security**, scroll down to Security, and click **Open Anyway**. This is needed once per version.
4. Allow Bluetooth when macOS asks, or the app can't find the microphones. It may ask again after an update.

SHA-256: \`$sha\`
NOTES
git tag -a $tag -m "Jim Production $version"
git push origin main $tag
gh release create $tag $dmg --title "Jim Production $version" --notes-file $tmp/notes.md --verify-tag
