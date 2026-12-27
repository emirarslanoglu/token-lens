#!/bin/bash
# Keeps private and unwanted files out of this public repository. CI runs it
# on every pull request; run it yourself before you push. Works on any system.
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
bad=0
report() { [[ -z "$2" ]] || { printf '%s\n%s\n\n' "$1" "$2" >&2; bad=1; }; }

files=$(git ls-files)
report "These files don't belong in the repository:" \
    "$(grep -E '(^|/)(Local\.xcconfig|\.DS_Store|\.env)$|\.(app|zip|dmg|pkg|p12|cer|provisionprofile|mobileprovision|xcresult|jsonl|sqlite|db|vscdb)(/|$)|^(upstream|private|build)/' <<< "$files")"
report "Home folders name a person. Use /Users/example in tests:" \
    "$(git grep -InoE '/Users/[A-Za-z0-9._-]+' -- . | grep -vE '/Users/(example|me|x|jane|other|\.\.\.)$')"
report "A signing team belongs in Config/Local.xcconfig, which isn't committed:" \
    "$(git grep -InE 'DEVELOPMENT_TEAM *= *"?[A-Z0-9]{10}\b' -- . | grep -v YOURTEAMID)"
report "This looks like a real key. Tests use made-up ones that say so:" \
    "$(git grep -InoE '(gh[pousr]_[A-Za-z0-9]{36}|github_pat_[A-Za-z0-9_]{50,}|sk-ant-(api|admin|oat)[0-9]{2}-[A-Za-z0-9_-]{80,}|AKIA[0-9A-Z]{16}|-----BEGIN [A-Z ]*PRIVATE KEY)' -- . | cut -c1-120)"
report "Larger than 2 MB:" "$(git ls-files -z | xargs -0 du -k 2>/dev/null | awk '$1 > 2048 {print $2}')"
report "Conflict markers:" "$(git grep -InE '^(<<<<<<<|>>>>>>>) ' -- .)"
report "Shell scripts with a syntax error:" \
    "$(git ls-files '*.sh' | while read -r script; do bash -n "$script" 2>&1; done)"

python3 scripts/strings.py check || bad=1
(cd scripts && python3 -m unittest -q test_update_model_prices) || bad=1
((bad)) || echo "Repository checks passed."
exit $bad
