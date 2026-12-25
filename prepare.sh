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
# The decoder and icon are only needed to build, which requires a Mac.
if [[ "$(uname)" == Darwin ]]; then
    bash decoder/install.sh
    xcrun swift branding/icon.swift upstream/Shared/Resources/Assets.xcassets/AppIcon.appiconset
fi
# Everything after this commit is what save.sh writes to work.patch.
git -C upstream add -A
git -C upstream -c user.name="Token Lens" -c user.email=token-lens@localhost -c commit.gpgsign=false \
    commit --quiet --no-verify -m "Token Lens baseline"
git -C upstream tag token-lens-base
if [[ -s work.patch ]]; then
    git -C upstream apply --whitespace=nowarn ../work.patch
    cp work.patch upstream/.git/token-lens-saved
else
    : > upstream/.git/token-lens-saved
fi
echo "Ready. Edit the sources in upstream/, then run ./save.sh"
if [[ "$(uname)" == Darwin ]]; then
    echo "To build, run open upstream/UsageNow.xcodeproj"
fi
