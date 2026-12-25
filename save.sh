#!/bin/bash
# Write the edits made in upstream/ to work.patch so they can be committed.
# With --check, only report whether upstream/ has edits that are not saved yet.
set -euo pipefail
cd "$(dirname "$0")"
saved=upstream/.git/token-lens-saved
if [[ ! -f "$saved" ]]; then
    echo "upstream/ was not created by the current prepare.sh. Move it aside and run ./prepare.sh" >&2
    exit 1
fi
new=$(mktemp)
trap 'rm -f "$new"' EXIT
git -C upstream add --intent-to-add --all
git -C upstream diff --no-ext-diff --no-color --binary --full-index \
    --src-prefix=a/ --dst-prefix=b/ token-lens-base > "$new"
if [[ "${1:-}" == --check ]]; then
    cmp -s "$new" "$saved" && exit 0
    echo "upstream/ has edits that are not in work.patch. Run ./save.sh first." >&2
    exit 1
fi
current=/dev/null
[[ -f work.patch ]] && current=work.patch
if ! cmp -s "$current" "$saved"; then
    echo "work.patch changed since upstream/ was prepared. Saving now would drop those changes." >&2
    echo "Move upstream/ aside, run ./prepare.sh and reapply your edits." >&2
    exit 1
fi
if grep -qE '^\+.*(DEVELOPMENT_TEAM = "?[A-Z0-9]{10}|/Users/'"$(id -un)"'/)' "$new"; then
    echo "The edits contain a signing team or a personal path. Keep those in Config/Local.xcconfig." >&2
    exit 1
fi
if [[ -s "$new" ]]; then
    cp "$new" work.patch
else
    rm -f work.patch
fi
cp "$new" "$saved"
echo "Saved. Files changed on top of the baseline:"
git -C upstream diff --stat token-lens-base
