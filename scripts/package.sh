#!/bin/bash
# Makes the files of a release: scripts/package.sh <build number> <folder>
# The app runs on Apple silicon and Intel and is signed ad hoc. CI runs this.
set -euo pipefail
cd "$(dirname "$0")/.."
number=$1
mkdir -p "$2"
out=$(cd "$2" && pwd)
[[ "$number" =~ ^[1-9][0-9]*$ ]] || { echo "Not a build number: $number" >&2; exit 2; }
if [[ -f Config/Local.xcconfig ]]; then
    echo "Config/Local.xcconfig would sign this with your own team. Use a clean clone." >&2
    exit 1
fi
xcodebuild -project UsageNow.xcodeproj -scheme UsageNow -configuration Release \
    -destination 'generic/platform=macOS' -derivedDataPath build -quiet \
    ONLY_ACTIVE_ARCH=NO CURRENT_PROJECT_VERSION="$number" LENS_UPDATES=download \
    CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO build
app="build/Build/Products/Release/Token Lens.app"
codesign --verify --deep --strict "$app"
[[ "$(lipo -archs "$app/Contents/MacOS/Token Lens" | tr ' ' '\n' | sort | xargs)" == "arm64 x86_64" ]]
rm -f "$out/Token-Lens.zip"
ditto -c -k --keepParent "$app" "$out/Token-Lens.zip"
(cd "$out" && shasum -a 256 Token-Lens.zip > Token-Lens.zip.sha256)
cp UsageNow/Resources/get.sh "$out/get.sh"
