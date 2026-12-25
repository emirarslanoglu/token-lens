#!/bin/bash
# Prepare the sources when a cloud session starts. Local checkouts are left alone.
[[ "${CLAUDE_CODE_REMOTE:-}" == true ]] || exit 0
cd "$CLAUDE_PROJECT_DIR" || exit 0
if [[ -e upstream ]]; then
    echo "upstream/ is already prepared."
elif output=$(./prepare.sh 2>&1); then
    echo "upstream/ is ready. Edit there, then run ./save.sh before committing."
else
    printf 'prepare.sh failed:\n%s\n' "$output"
    echo "If cloning usagenow/usagenow was refused, tell the user to add that repository to the session."
fi
