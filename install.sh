#!/bin/bash
# Builds Token Lens from this checkout and installs it. Needs a Mac with
# Xcode 26 or later.
#
#   ./install.sh                  into /Applications or ~/Applications, over
#                                 the copy that is there
#   ./install.sh --replace <app>  over this copy
#
# The app's own updater adds --build <number> and --from-app.
#
# Signing settings come from Config/Local.xcconfig if there is one, or else
# from the last install that had one. Without either, the build is ad-hoc
# signed: everything but the desktop widget works.
set -euo pipefail

main() {
    cd "$(dirname "$0")"
    local number='' app='' from_app=false
    while (($#)); do
        case "$1" in
            --build) number=$2; shift 2 ;;
            --replace) app=$2; shift 2 ;;
            --from-app) from_app=true; shift ;;
            *) echo "Unknown option $1" >&2; exit 2 ;;
        esac
    done
    [[ "$(uname)" == Darwin ]] || { echo "Token Lens builds on a Mac only." >&2; exit 1; }

    local name="Token Lens.app" folder
    if [[ -z "$app" ]]; then
        app="$HOME/Applications/$name"
        for folder in /Applications "$HOME/Applications"; do
            if [[ -d "$folder/$name" ]]; then app="$folder/$name"; break; fi
        done
    fi
    folder=$(dirname "$app")
    mkdir -p "$folder"
    [[ -w "$folder" ]] || { echo "$folder can't be written to." >&2; exit 1; }

    # The number of the last published version this checkout contains.
    if [[ -z "$number" ]]; then
        number=$(git describe --tags --match 'build-*' --abbrev=0 2>/dev/null || echo build-1)
        number=${number#build-}
    fi

    local support="$HOME/Library/Application Support/Token Lens"
    if [[ ! -f Config/Local.xcconfig && -f "$support/Local.xcconfig" ]]; then
        cp "$support/Local.xcconfig" Config/Local.xcconfig
        restored=Config/Local.xcconfig
    fi

    # An installed Debug copy keeps its settings only if it stays one.
    local id='' configuration=Release
    if [[ -d "$app" ]]; then
        id=$(defaults read "$app/Contents/Info" CFBundleIdentifier)
        [[ "$id" != *.Debug ]] || configuration=Debug
    fi

    # xcode-select may point to the smaller Command Line Tools.
    if ! xcodebuild -version >/dev/null 2>&1 && [[ -d /Applications/Xcode.app ]]; then
        export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
    fi
    xcodebuild -version >/dev/null || { echo "Install Xcode 26 or later and open it once." >&2; exit 1; }

    work_install=$(mktemp -d)
    trap 'rm -rf "$work_install" ${restored:+"$restored"}' EXIT
    echo "STEP build"
    xcodebuild -project UsageNow.xcodeproj -scheme UsageNow -configuration "$configuration" \
        -destination "platform=macOS,arch=$(uname -m)" -derivedDataPath "$work_install/build" -quiet \
        ONLY_ACTIVE_ARCH=YES CURRENT_PROJECT_VERSION="$number" build >&2
    local built="$work_install/build/Build/Products/$configuration/$name"
    codesign --verify --deep --strict "$built"
    local new_id
    new_id=$(defaults read "$built/Contents/Info" CFBundleIdentifier)
    if [[ -n "$id" && "$id" != "$new_id" ]]; then
        echo "The installed copy is $id and this one $new_id, so it would lose its settings." >&2
        echo "Set LENS_APP_ID in Config/Local.xcconfig, or move the installed copy to the Trash first." >&2
        exit 1
    fi

    echo "STEP install"
    # Copied beside the installed app first, so that swapping is only renaming.
    # Not named .app, or macOS would register it as another copy.
    local new="$folder/.token-lens-new" old="$folder/.token-lens-old"
    rm -rf "$new"
    if [[ -e "$old" ]]; then
        echo "$old is left from an install that was interrupted. Check it and remove it." >&2
        exit 1
    fi
    ditto "$built" "$new"

    if $from_app; then
        echo READY
        # The app was reading this. It is about to quit.
        exec >/dev/null
    elif [[ -n "$id" ]] && running "$app"; then
        osascript -e "tell application id \"$id\" to quit" >/dev/null
    fi
    local waited=0
    while running "$app"; do
        if ((++waited > 60)); then
            rm -rf "$new"
            echo "Token Lens didn't quit, so nothing was changed." >&2
            exit 1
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

    mkdir -p "$support"
    if [[ -f Config/Local.xcconfig ]]; then
        install -m 600 Config/Local.xcconfig "$support/Local.xcconfig" || true
    fi
    if [[ -d "$old" ]]; then
        # Keep one step back, zipped so that macOS doesn't see a second copy.
        # Gone before the new copy opens, or its widget could keep running.
        mkdir -p "$work_install/previous"
        mv "$old" "$work_install/previous/$name" &&
            ditto -c -k --keepParent "$work_install/previous/$name" "$support/Previous version.zip" || true
        rm -rf "$work_install/previous"
    fi
    open "$app"
    echo "Installed build $number in $folder"
}

# Only the app itself, not its widget.
running() { pgrep -f "^$1/Contents/MacOS/" >/dev/null; }

main "$@"
exit
