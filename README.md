![Token Lens — illustrative token counts for today and the last 30 days](docs/overview.svg)

# Token Lens

See how many tokens you used today and over the past 30 days alongside your remaining quota. This independent macOS app based on [UsageNow v1.5.0](https://github.com/usagenow/usagenow/tree/v1.5.0) adds local Antigravity history and brings token totals to macOS widgets for Codex, Claude Code and Antigravity.

[Quick start](#quick-start) · [Help with your own agent](#help-with-your-own-agent) · [How it works](#how-it-works) · [License](#license-and-credits)

The illustration uses sample data.

## Quick start

You'll need macOS 15 or later. Open **Terminal**, paste this line and press Return:

```bash
curl -fsSL https://github.com/emirarslanoglu/token-lens/releases/latest/download/get.sh | bash
```

It downloads the app, compares its checksum, puts it into your Applications folder and opens it. You can [read the script](UsageNow/Resources/get.sh) first. Enable your providers in Settings.

To install without Terminal, download **Token-Lens.zip** from the [latest release](https://github.com/emirarslanoglu/token-lens/releases/latest), unzip it and move the app into Applications. macOS then blocks the first start, because Token Lens isn't notarized: that needs a paid Apple membership. Go to **System Settings › Privacy & Security** and click [**Open Anyway**](https://support.apple.com/en-us/102445).

The optional command line tool is called [`tokenlens`](docs/cli.md). To build the app yourself, see [Development](#development).

### Updates

Token Lens asks GitHub once a day whether there is a new build and shows it in the menu bar window. **Update Now** downloads it and restarts the app. **Settings › General** has a switch to install new builds by themselves and one to turn the check off. The check sends no information about you.

If you connected a provider with an API key, macOS may ask after an update whether Token Lens can use the key.

## Help with your own agent

You don't need to know how to code. Open Claude Code, Codex or another agent in an empty folder and send it this:

```text
Help improve Token Lens: https://github.com/emirarslanoglu/token-lens

Get the repository, read AGENTS.md and follow it. Look at the open issues and
pull requests, then tell me in simple words, in my language, what you could do
here and which one you would pick. Start after I agree.

Ask me before you post anything on GitHub. Never put my name, my files, my
projects or my token counts into it.
```

Ideas, problems and work in progress are all in the [issues](https://github.com/emirarslanoglu/token-lens/issues). [Add yours](https://github.com/emirarslanoglu/token-lens/issues/new/choose), or see [how to help](CONTRIBUTING.md).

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
| Antigravity history | The [reader](UsageNow/Providers/Antigravity/AntigravityActivityReader.swift) scans local IDE and CLI databases in read-only mode and reconciles duplicate request records. |
| Widget | Limits are rings or one large percentage. Medium and large also show today's tokens of all chosen providers and 14 days of activity. A provider without a percentage shows its tokens and never an empty ring. |
| Cost estimates | Model aliases, cache pricing (including Claude's five-minute and one-hour writes) and long-context thresholds feed into API-equivalent estimates. Subscription charges and quota resets are separate. |
| Refresh | The menu bar spinner animates only during refresh. Widget recovery handles registration after upgrades. |

The history reader works independently of live quota checks. Missing local records can leave gaps in the totals. Provider connections may still use the network as described in [provider connections](docs/provider-connections.md).

### Reading index

For Claude Code and Codex, Token Lens remembers how far it read each session file, so a launch or All Time only reads what was added since. The index is in `~/Library/Application Support/<bundle identifier>/SessionIndex`, readable only by you. It holds session file names, timestamps, session and response identifiers, model names and token counts, and for Claude Code the effort and whether a subagent, skill or MCP server was involved, but not which. It also holds the usage limits recorded in the sessions: limit notices from Claude Code, and the plan type and limit windows (length, percent used, reset time) from Codex. It holds no text from sessions and no folder names.

A session still in use is written again only after five quiet minutes or 4 MB of growth, which keeps disk writes small.

When Claude Code or Codex deletes old sessions, their counts stay in the index and in All Time, without a folder. The 30-day views only count sessions still on this Mac. To forget deleted sessions, quit the app and delete the index: the next launch reads the remaining sessions again.

## Development

You'll need Xcode 26 or later. Open `UsageNow.xcodeproj`, or work from the command line:

```bash
./install.sh               # builds this checkout and installs it
./test.sh                  # the most important tests, --all for every test
./scripts/check-repo.sh    # private data, translations, prices
```

Without Xcode you can still change the code. GitHub Actions builds the app, runs every test and tries an install and an update for each pull request. Tests use synthetic records. [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) explains the code and [AGENTS.md](AGENTS.md) how to work on it.

## License and credits

Token Lens is available under the [MIT License](LICENSE). It is based on [UsageNow v1.5.0](https://github.com/usagenow/usagenow/tree/v1.5.0), whose source it contains with changes, under the same license and copyright notice. The Antigravity metadata mapping adapts work from [T3 Code v0.1.11](https://github.com/pingdotgg/t3code/tree/v0.1.11) under its [MIT license](UsageNow/Resources/T3-Code-LICENSE.txt). Compressed sessions are read with [Zstandard 1.5.7](https://github.com/facebook/zstd/tree/f8745da6ff1ad1e7bab384bd1f9d742439278e99) under its [BSD license](UsageNow/Resources/Zstandard-LICENSE.txt).

Token Lens is independent of UsageNow and of the providers it shows. The UsageNow [name, logo, icon and brand assets](https://github.com/usagenow/usagenow/blob/v1.5.0/CONTRIBUTING.md#brand-assets) belong to UsageNow, aren't covered by the license and aren't included here. Provider names and logos belong to their owners and only identify the service.
