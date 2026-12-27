#!/bin/bash
# Builds Token Lens from this checkout and installs it, for people who change
# the code. Needs a Mac with Xcode 26 or later. To only use the app, see the
# README: that needs neither.
#
#   ./install.sh                  into /Applications or ~/Applications, over
#                                 the copy that is there
#   ./install.sh --replace <app>  over this copy
#
# The app's own updater adds --build <number> and --from-app.
#
# Signing settings come from Config/Local.xcconfig if there is one, or else
# from the last install that had one. Without either, the build is signed
# ad hoc.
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
    if [[ -f Config/Local.xcconfig ]]; then
        mkdir -p "$support"
        install -m 600 Config/Local.xcconfig "$support/Local.xcconfig"
    fi
    local options=(--app "$built" --replace "$app")
    ! $from_app || options+=(--from-app)
    UsageNow/Resources/get.sh "${options[@]}"
}

main "$@"
exit
