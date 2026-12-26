# Token Lens

A macOS menu bar app and widget, kept as patches on top of UsageNow v1.5.0.
This repository is public. `upstream/` holds the full sources and is not committed.

## Changing code

1. Run `./prepare.sh` if `upstream/` is missing. Cloud sessions do this at startup.
2. Edit the Swift sources in `upstream/`.
3. Run `./save.sh`. It writes every edit to `work.patch`.
4. Commit `work.patch` on a branch, push it and open a pull request.

Never edit a `.patch` file by hand. Edits in `upstream/` that are not saved are lost with the session.
`./sync.sh` pulls new commits and rebuilds `upstream/` on a Mac.

| Path | Contents |
| --- | --- |
| `changes.patch`, `additions/` | Earlier work, part of the baseline. Leave as is. Both are written against the branded sources. |
| `work.patch` | All newer edits, written by `save.sh` |
| `branding/` | Name, icon, identifiers and build number, applied by `apply.py` |
| `decoder/` | Zstandard reader for Codex archives |

Changes to `branding/` or `decoder/` take effect after `upstream/` is prepared again. Save first.

## Building and testing

Building needs a Mac with Xcode 26 or later: `./test.sh`, or `./test.sh --all`.
On Linux there is no way to compile the app. Push the branch and read the **CI** workflow, which builds and tests on macOS.
Do not say a change works until that run is green. Widgets, menus and live provider data still need a check on a real Mac.

## Rules

- Module, target and scheme names stay `UsageNow`. Text shown to users says Token Lens.
- Do not commit UsageNow names, logos or icons as assets, or built apps. See the README credits.
- Do not commit signing settings, personal paths, real usage logs or account data. Tests use synthetic records.
- Add tests for new parsing or pricing logic. Take prices from the provider's official page.
