![Token Lens — illustrative token counts for today and the last 30 days](overview.svg)

# Token Lens

See how many tokens you used today and over the past 30 days alongside your remaining quota. This independent macOS app based on [UsageNow v1.1.2](https://github.com/usagenow/usagenow/tree/v1.1.2) adds local Antigravity history and brings token totals to macOS widgets for Codex, Claude Code and Antigravity.

[Quick start](#quick-start) · [How it works](#how-it-works) · [Tests](#tests) · [License](#license-and-credits)

The illustration uses sample data. This repository distributes source changes only.

## Quick start

You'll need macOS 15 or later, Xcode 26 or later, Git and Python 3.

```bash
git clone https://github.com/emirarslanoglu/token-lens.git
cd token-lens
./prepare.sh
open upstream/UsageNow.xcodeproj
```

Select the **UsageNow** scheme and **My Mac**, then press **⌘R**. Enable your providers in Settings. The scheme keeps its upstream name for build compatibility. It produces **Token Lens.app** with a separate bundle identifier, a custom icon and a **Token Lens** widget. The optional CLI is called `tokenlens`.

For the desktop widget, copy `upstream/Config/Local.xcconfig.example` to `upstream/Config/Local.xcconfig` and configure your signing team and identity before building. The app and widget need a shared App Group. The default ad-hoc build is enough to explore the menu bar.

The script downloads [one pinned revision](https://github.com/usagenow/usagenow/commit/d0bfdb2a04c6d417d8febe94207232a78d48bfa9), checks its commit ID, applies [the patch](changes.patch) and copies [new Swift files, tests and notices](additions/) into the checkout. The [branding scripts](branding/) replace the upstream artwork and generate the app icon locally. Updates from the upstream app are disabled. It stops if `upstream/` already exists. Move that directory aside before preparing another build.

## All Time

Choose **All Time** in the menu bar popover or switch periods in **Overview**. The first scan reads dated activity retained on this Mac, including compressed Codex sessions. Select an account or provider to narrow the totals. Each card shows the first and last recorded days, activity chart, model breakdown and estimated cost when available. A ≥ sign means some usage could not be priced.

### Codex pricing coverage

Token Lens streams JSONL and Zstandard archives locally. It deduplicates responses and applies the bundled price schedule to each request, including cache reads and long-context pricing. The daily chart and request count cover readable logs.

The thread index can reach further back. If it contains more tokens, only the net difference is allocated across threads with missing data, in proportion to each shortfall. For those tokens the app estimates cost at the thread model's rate on its start date using the observed token mix for that model (at least 20 requests) or the pooled Codex mix. This is a separate estimate. Unpriced models are excluded. The start-month table groups whole thread lifetimes and can differ from actual monthly consumption.

Use **Refresh** to rescan. Deleted logs cannot supply request details. The regular menu bar and widgets keep their rolling 30-day window.

## How it works

| Feature | What changes |
| --- | --- |
| Antigravity history | The [reader](additions/UsageNow/Providers/Antigravity/AntigravityActivityReader.swift) scans local IDE and CLI databases in read-only mode and reconciles duplicate request records. |
| Widget | Larger layouts show today's tokens and a rolling 30-day count when available. Compact rows prioritize the 30-day total. |
| Cost estimates | Model aliases, cache pricing and long-context thresholds feed into API-equivalent estimates. Subscription charges and quota resets are separate. |
| Refresh | The menu bar spinner animates only during refresh. Widget recovery handles registration after upgrades. |

The history reader works independently of live quota checks. Missing local records can leave gaps in the totals. Provider connections may still use the network as described in the [upstream guide](https://github.com/usagenow/usagenow/blob/v1.1.2/docs/provider-connections.md).

## Tests

From the repository root after setup, run the focused Swift tests with synthetic usage records and widget fixtures.

```bash
cd upstream
xcodebuild -project UsageNow.xcodeproj -scheme UsageNow -destination 'platform=macOS' test \
  -only-testing:UsageNowTests/CodexArchiveTests \
  -only-testing:UsageNowTests/AllTimeTests \
  -only-testing:UsageNowTests/OverviewReadingTests \
  -only-testing:UsageNowTests/AntigravityActivityTests \
  -only-testing:UsageNowTests/ModelPricingTests \
  -only-testing:UsageNowTests/WidgetSnapshotWriterTests \
  -only-testing:UsageNowTests/WidgetSnapshotStoreTests \
  -only-testing:UsageNowTests/WidgetTimelineTests \
  -only-testing:UsageNowTests/WidgetUpgradeRecoveryTests
```

## License and credits

Source changes are distributed under the [MIT License](LICENSE). The base application is by [UsageNow](https://github.com/usagenow/usagenow). The Antigravity metadata mapping adapts work from [T3 Code v0.1.11](https://github.com/pingdotgg/t3code/tree/v0.1.11) under its [MIT license](additions/UsageNow/Resources/T3-Code-LICENSE.txt).

Setup builds a local decoder from [Zstandard 1.5.7](https://github.com/facebook/zstd/tree/f8745da6ff1ad1e7bab384bd1f9d742439278e99) and bundles its [BSD license](https://github.com/facebook/zstd/blob/v1.5.7/LICENSE).

Token Lens is independent of UsageNow and the providers listed above. UsageNow retains its [name, logo, icon and brand assets](https://github.com/usagenow/usagenow/blob/v1.1.2/CONTRIBUTING.md#brand-assets). Those assets are excluded from this repository and its license.
