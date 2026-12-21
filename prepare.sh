#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
base=d0bfdb2a04c6d417d8febe94207232a78d48bfa9
if [[ -e upstream || -L upstream ]]; then
    echo "upstream already exists. Move it aside to preserve your work before preparing again." >&2
    exit 1
fi
git clone --quiet --depth 1 --branch v1.1.2 https://github.com/usagenow/usagenow.git upstream
if [[ "$(git -C upstream rev-parse HEAD)" != "$base" ]]; then
    echo "Unexpected upstream revision. No changes applied." >&2
    exit 1
fi
git -C upstream apply --check ../changes.patch
git -C upstream apply ../changes.patch
cp -R additions/. upstream/
python3 branding/apply.py
git -C upstream apply ../all-time.patch
git -C upstream apply ../codex-cost.patch
bash decoder/install.sh
xcrun swift branding/icon.swift upstream/Shared/Resources/Assets.xcassets/AppIcon.appiconset
echo "Ready. Run open upstream/UsageNow.xcodeproj"
