#!/bin/bash
# Installs Token Lens. Neither Xcode nor an Apple account is needed.
#
#   curl -fsSL https://github.com/emirarslanoglu/token-lens/releases/latest/download/get.sh | bash
#
# It downloads the newest build from GitHub, compares its checksum, puts the
# app into the Applications folder and opens it. An installed copy is
# replaced and kept as a zip file in ~/Library/Application Support/Token Lens.
# Settings and history stay. The app runs this script for its updates too.
#
#   --tag build-<n>    this build instead of the newest one
#   --file <zip>       this file, with its .sha256 beside it
#   --app <app>        this app, already built (used by install.sh)
#   --replace <app>    over this copy
#   --from-app         started by the app, which quits when it reads READY
set -euo pipefail

name="Token Lens.app"
releases=https://github.com/emirarslanoglu/token-lens/releases
support="$HOME/Library/Application Support/Token Lens"

fail() { echo "$1" >&2; exit 1; }

# Only the app itself, not its widget.
running() { pgrep -f "^$1/Contents/MacOS/" >/dev/null; }

identifier() { defaults read "$1/Contents/Info" CFBundleIdentifier; }

# In a function, so that bash has read all of it before anything changes.
main() {
    local tag='' file='' built='' app='' from_app=false
    while (($#)); do
        case "$1" in
            --tag) tag=$2; shift 2 ;;
            --file) file=$2; shift 2 ;;
            --app) built=$2; shift 2 ;;
            --replace) app=$2; shift 2 ;;
            --from-app) from_app=true; shift ;;
            *) echo "Unknown option $1" >&2; exit 2 ;;
        esac
    done
    [[ -z "$tag" || "$tag" =~ ^build-[1-9][0-9]*$ ]] || exit 2
    [[ -z "$app" || "$app" == *.app ]] || exit 2
    [[ "$(uname)" == Darwin ]] || fail "Token Lens is a Mac app."
    (($(sw_vers -productVersion | cut -d. -f1) >= 15)) || fail "Token Lens needs macOS 15 or later."

    if $from_app && [[ -z "$built" ]]; then
        mkdir -p "$HOME/Library/Logs/Token Lens"
        exec 2>"$HOME/Library/Logs/Token Lens/update.log"
    fi
    work=$(mktemp -d)
    trap 'rm -rf "$work"' EXIT

    if [[ -z "$app" ]]; then
        local place
        for place in /Applications "$HOME/Applications"; do
            if [[ -d "$place/$name" ]]; then app="$place/$name"; break; fi
        done
        if [[ -z "$app" ]]; then
            [[ -w /Applications ]] && app="/Applications/$name" || app="$HOME/Applications/$name"
        fi
    fi
    local folder
    folder=$(dirname "$app")
    mkdir -p "$folder"
    [[ -w "$folder" ]] || fail "$folder can't be written to."

    if [[ -z "$built" ]]; then
        echo "STEP download"
        local zip="$work/Token-Lens.zip"
        if [[ -n "$file" ]]; then
            cp "$file" "$zip"
            cp "$file.sha256" "$zip.sha256"
        else
            local from="$releases/latest/download"
            [[ -z "$tag" ]] || from="$releases/download/$tag"
            curl -fsSL --proto '=https' --retry 2 "$from/Token-Lens.zip" -o "$zip"
            curl -fsSL --proto '=https' --retry 2 "$from/Token-Lens.zip.sha256" -o "$zip.sha256"
        fi
        (cd "$work" && shasum -a 256 --check --status Token-Lens.zip.sha256) ||
            fail "The download is damaged. Nothing was changed."
        ditto -x -k "$zip" "$work/new"
        built="$work/new/$name"
        [[ -z "$tag" || "build-$(defaults read "$built/Contents/Info" CFBundleVersion)" == "$tag" ]] ||
            fail "The file isn't $tag. Nothing was changed."
    fi
    codesign --verify --deep --strict "$built"

    local id=''
    if [[ -d "$app" ]]; then
        id=$(identifier "$app")
        if [[ "$id" != "$(identifier "$built")" ]]; then
            fail "The installed copy is $id and this one $(identifier "$built"), so it would lose its settings. Nothing was changed."
        fi
    fi

    echo "STEP install"
    # Copied beside the installed app first, so that swapping is only renaming.
    # Not named .app, or macOS would register it as another copy.
    local new="$folder/.token-lens-new" old="$folder/.token-lens-old"
    [[ ! -e "$old" ]] || fail "$old is left from an install that was interrupted. Check it and remove it."
    rm -rf "$new"
    ditto "$built" "$new"

    if $from_app; then
        echo READY
        # The app was reading this. It is about to quit.
        exec >/dev/null
    elif [[ -n "$id" ]] && running "$app"; then
        osascript -e "tell application id \"$id\" to quit" >/dev/null </dev/null
    fi
    local waited=0
    while running "$app"; do
        if ((++waited > 60)); then
            rm -rf "$new"
            fail "Token Lens didn't quit, so nothing was changed."
        fi
        sleep 0.5
    done

    # macOS starts the widget again from the new copy.
    pkill -f "^$app/Contents/PlugIns/" || true
    [[ ! -d "$app" ]] || mv "$app" "$old"
    if ! mv "$new" "$app"; then
        [[ ! -d "$old" ]] || mv "$old" "$app"
        open "$app"
        exit 1
    fi
    if [[ -d "$old" ]]; then
        # Keep one step back, zipped so that macOS doesn't see a second copy.
        # Gone before the new copy opens, or its widget could keep running.
        mkdir -p "$support" "$work/previous"
        mv "$old" "$work/previous/$name" &&
            ditto -c -k --keepParent "$work/previous/$name" "$support/Previous version.zip" || true
        rm -rf "$work/previous"
    fi
    open "$app"
    echo "Installed build $(defaults read "$app/Contents/Info" CFBundleVersion) in $folder. Look for it in the menu bar."
}

main "$@"
exit
