#!/bin/bash
# Regenerates UsageNow/Providers/Codex/LensArchive.c, which is committed:
# the single-file decoder of Zstandard 1.5.7 followed by reader.c. Needed only
# after a change to reader.c or for a new Zstandard version.
set -euo pipefail
cd "$(dirname "$0")/../.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
git -c advice.detachedHead=false clone -q --depth 1 --branch v1.5.7 https://github.com/facebook/zstd.git "$tmp/zstd"
test "$(git -C "$tmp/zstd" rev-parse HEAD)" = f8745da6ff1ad1e7bab384bd1f9d742439278e99
(cd "$tmp/zstd/build/single_file_libs" && ./create_single_file_decoder.sh >/dev/null)
cat "$tmp/zstd/build/single_file_libs/zstddeclib.c" scripts/archive-decoder/reader.c > UsageNow/Providers/Codex/LensArchive.c
cp "$tmp/zstd/LICENSE" UsageNow/Resources/Zstandard-LICENSE.txt
