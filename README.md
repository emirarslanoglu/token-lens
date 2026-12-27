![Token Lens — illustrative token counts for today and the last 30 days](overview.svg)

# Token Lens

See how many tokens you used today and over the past 30 days alongside your remaining quota. This independent macOS app based on [UsageNow v1.5.0](https://github.com/usagenow/usagenow/tree/v1.5.0) adds local Antigravity history and brings token totals to macOS widgets for Codex, Claude Code and Antigravity.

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

The script downloads [one pinned revision](https://github.com/usagenow/usagenow/commit/11d86e76a989d9b9e91e57a6f887fbe2586ef41b), checks its commit ID and runs the [branding scripts](branding/), which replace the upstream artwork and generate the app icon locally. It then copies [new Swift files, tests and notices](additions/) into the checkout and applies [the patch](changes.patch). Updates from the upstream app are disabled. It stops if `upstream/` already exists.

## All Time

Choose **All Time** in the menu bar popover or switch periods in **Overview**. The first scan reads dated activity retained on this Mac, including compressed Codex sessions. Select an account or provider to narrow the totals. Each card shows the first and last recorded days, activity chart, model breakdown and estimated cost when available. A ≥ sign means some usage could not be priced.

### Projects

**Overview** splits the tokens of Claude Code, Codex and Antigravity by the folder each session ran in. Working copies under `.claude/worktrees` and subfolders count for their project, and folders with the same name share a row. Hover over a name to see its folders. **Outside projects** holds work in general or temporary folders such as Desktop, and activity whose folder is not recorded.

Folder names stay in memory and are read from the sessions again after a launch. Privacy Mode hides the list, and it is left out of the CSV export, the widget and diagnostic reports.

### Where tokens went

This card in **Overview** lists the five Claude Code sessions that used the most tokens in the selected period, with their project, start, tokens and estimated cost. Below are the shares of subagents, MCP results, skills, cache reads and each effort level, as Claude Code recorded them. The first four overlap, so they don't add up. An MCP result counts for the response that worked on it, not the one that called the tool.

Session titles are never read, because they come from the conversation. The names of skills and MCP servers are neither kept nor shown. Privacy Mode hides the card, and it is left out of the CSV export, the widget and diagnostic reports. Turn it off with its close button or in **Settings › General**.

### Weekly summary and subscription value

The **Weekly summary** card in **Overview** covers the last complete calendar week and compares it with the one before. Turn on **Weekly summary** in **Settings › Notifications** to also get it as a notification at the start of each week. It names no projects.

**Subscription value** shows what each account's last 30 days would have cost at API prices. Enter your monthly price in US dollars to see how many times over that is. Prices you enter stay in the app's preferences on this Mac.

### Codex pricing coverage

Token Lens streams JSONL and Zstandard archives locally. It deduplicates responses and applies the bundled price schedule to each request, including cache reads and long-context pricing. The daily chart and request count cover readable logs.

The thread index can reach further back. If it contains more tokens, only the net difference is allocated across threads with missing data, in proportion to each shortfall. For those tokens the app estimates cost at the thread model's rate on its start date using the observed token mix for that model (at least 20 requests) or the pooled Codex mix. This is a separate estimate. Unpriced models are excluded. The start-month table groups whole thread lifetimes and can differ from actual monthly consumption.

Use **Refresh** to look for new activity. Logs deleted before Token Lens read them cannot supply request details. The regular menu bar and widgets keep their rolling 30-day window.

## How it works

| Feature | What changes |
| --- | --- |
| Antigravity history | The [reader](additions/UsageNow/Providers/Antigravity/AntigravityActivityReader.swift) scans local IDE and CLI databases in read-only mode and reconciles duplicate request records. |
| Widget | Limits are rings or one large percentage. Medium and large also show today's tokens of all chosen providers and 14 days of activity. A provider without a percentage shows its tokens and never an empty ring. |
| Cost estimates | Model aliases, cache pricing (including Claude's five-minute and one-hour writes) and long-context thresholds feed into API-equivalent estimates. Subscription charges and quota resets are separate. |
| Refresh | The menu bar spinner animates only during refresh. Widget recovery handles registration after upgrades. |

The history reader works independently of live quota checks. Missing local records can leave gaps in the totals. Provider connections may still use the network as described in the [upstream guide](https://github.com/usagenow/usagenow/blob/v1.5.0/docs/provider-connections.md).

### Reading index

For Claude Code and Codex, Token Lens remembers how far it read each session file, so a launch or All Time only reads what was added since. The index is in `~/Library/Application Support/<bundle identifier>/SessionIndex`, readable only by you. It holds session file names, timestamps, session and response identifiers, model names and token counts, and for Claude Code the effort and whether a subagent, skill or MCP server was involved, but not which. It also holds the usage limits recorded in the sessions: limit notices from Claude Code, and the plan type and limit windows (length, percent used, reset time) from Codex. It holds no text from sessions and no folder names.

A session still in use is written again only after five quiet minutes or 4 MB of growth, which keeps disk writes small.

When Claude Code or Codex deletes old sessions, their counts stay in the index and in All Time, without a folder. The 30-day views only count sessions still on this Mac. To forget deleted sessions, quit the app and delete the index: the next launch reads the remaining sessions again.

## Tests

From the repository root after setup, run the focused Swift tests with synthetic usage records and widget fixtures. Add `--all` for every test.

```bash
./test.sh
```

GitHub Actions prepares the sources, builds the app and runs every test on macOS for each pull request.

## Development

Edit the sources in `upstream/`, then run `./save.sh`. It writes your changes to `work.patch`, which `prepare.sh` applies last. Commit that file. `./sync.sh` pulls new commits and rebuilds `upstream/`, keeping your `Local.xcconfig`.

You can edit on any system with Git and Python 3. Building needs a Mac. [AGENTS.md](AGENTS.md) has the instructions for coding agents, and Claude Code cloud sessions prepare the sources at startup.

## License and credits

Source changes are distributed under the [MIT License](LICENSE). The base application is by [UsageNow](https://github.com/usagenow/usagenow). The Antigravity metadata mapping adapts work from [T3 Code v0.1.11](https://github.com/pingdotgg/t3code/tree/v0.1.11) under its [MIT license](additions/UsageNow/Resources/T3-Code-LICENSE.txt).

Setup builds a local decoder from [Zstandard 1.5.7](https://github.com/facebook/zstd/tree/f8745da6ff1ad1e7bab384bd1f9d742439278e99) and bundles its [BSD license](https://github.com/facebook/zstd/blob/v1.5.7/LICENSE).

Token Lens is independent of UsageNow and the providers listed above. UsageNow retains its [name, logo, icon and brand assets](https://github.com/usagenow/usagenow/blob/v1.5.0/CONTRIBUTING.md#brand-assets). Those assets are excluded from this repository and its license.
