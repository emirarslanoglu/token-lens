#!/bin/bash
# Installs a published version of Token Lens in place of this one. The app
# runs it. It only fetches the source; the rest is up to that version's own
# install.sh.
# Usage: update.sh build-<number> <path of the installed app>
set -euo pipefail

# In a function, so that bash has read all of it before the app moves.
main() {
    local tag=$1 app=$2
    [[ "$tag" =~ ^build-[1-9][0-9]*$ && "$app" == *.app ]] || exit 2
    local logs="$HOME/Library/Logs/Token Lens"
    mkdir -p "$logs"
    exec 2>"$logs/update.log"
    work=$(mktemp -d)
    trap 'rm -rf "$work"' EXIT
    echo "STEP download"
    GIT_TERMINAL_PROMPT=0 git -c advice.detachedHead=false clone --quiet --depth 1 --branch "$tag" \
        https://github.com/emirarslanoglu/token-lens.git "$work/source"
    "$work/source/install.sh" --build "${tag#build-}" --replace "$app" --from-app
}
main "$@"
exit
