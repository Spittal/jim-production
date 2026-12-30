# Shared by the scripts: use the full Xcode even if xcode-select points at the command-line tools.
[[ -d /Applications/Xcode.app ]] && export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
cd "${0:A:h}/.."
derived=.build/xcode
app=$derived/Build/Products/Debug/JimProduction.app
