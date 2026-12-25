#!/bin/bash
# Run the focused Swift tests, or every test with --all. Requires a Mac with Xcode.
set -euo pipefail
cd "$(dirname "$0")/upstream"
only=()
if [[ "${1:-}" == --all ]]; then
    shift
else
    for suite in CodexArchiveTests AllTimeTests OverviewReadingTests AntigravityActivityTests ModelPricingTests \
        WidgetSnapshotWriterTests WidgetSnapshotStoreTests WidgetTimelineTests WidgetUpgradeRecoveryTests; do
        only+=("-only-testing:UsageNowTests/$suite")
    done
fi
exec xcodebuild -project UsageNow.xcodeproj -scheme UsageNow -destination 'platform=macOS' \
    test ${only[@]+"${only[@]}"} "$@"
