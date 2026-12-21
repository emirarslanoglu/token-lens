#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -r "$tmp"' EXIT
git -c advice.detachedHead=false clone -q --depth 1 --branch v1.5.7 https://github.com/facebook/zstd.git "$tmp/zstd"
test "$(git -C "$tmp/zstd" rev-parse HEAD)" = f8745da6ff1ad1e7bab384bd1f9d742439278e99
(cd "$tmp/zstd/build/single_file_libs" && ./create_single_file_decoder.sh >/dev/null)
cat "$tmp/zstd/build/single_file_libs/zstddeclib.c" decoder/reader.c > upstream/UsageNow/Providers/Codex/LensArchive.c
cp "$tmp/zstd/LICENSE" upstream/UsageNow/Resources/Zstandard-LICENSE.txt
cp decoder/LensArchive.h upstream/Config/
