#!/bin/bash
# Pull the latest commits and rebuild upstream/, keeping local signing settings.
set -euo pipefail
cd "$(dirname "$0")"
if [[ -e upstream ]]; then
    ./save.sh --check
fi
git pull --ff-only
old=
if [[ -e upstream ]]; then
    old=.previous/$(date +%Y%m%d-%H%M%S)
    mkdir -p .previous
    mv upstream "$old"
fi
if ! ./prepare.sh; then
    if [[ -n "$old" ]]; then
        echo "Preparing failed. The previous sources are in $old" >&2
    fi
    exit 1
fi
if [[ -n "$old" ]]; then
    if [[ -f "$old/Config/Local.xcconfig" ]]; then
        cp "$old/Config/Local.xcconfig" upstream/Config/
    fi
    echo "The previous sources are in $old"
fi
