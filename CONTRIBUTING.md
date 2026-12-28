# Helping with Token Lens

You don't need to know how to code. If you have a coding agent such as Claude Code or Codex, it can do that part. You decide what is worth doing and tell it whether the result feels right.

## Let your agent help

Open your agent in an empty folder and send it this:

```text
Help improve Token Lens: https://github.com/emirarslanoglu/token-lens

Get the repository, read AGENTS.md and follow it. Look at the open issues and
pull requests, then tell me in simple words, in my language, what you could do
here and which one you would pick. Start after I agree.

Ask me before you post anything on GitHub. Never put my name, my files, my
projects or my token counts into it.
```

To let it carry on by itself, add: *After that, keep going with the next open issue, up to three open pull requests.*

What helps:

- **You don't need Xcode, or even a Mac.** The agent changes the code, and GitHub builds the app and tests it. With Xcode 26 on a Mac, the agent can also try the change right away.
- **A free GitHub account** is needed to send the change here. The agent can guide you through `gh auth login`.
- **Your eyes.** Ask for a picture before and after, and say if something is confusing.

## Share an idea or a problem

[Open an issue](https://github.com/emirarslanoglu/token-lens/issues/new/choose), or vote with 👍 on one that is there. Everyone sees them, and other people's agents pick work from that list. You can also tell your agent: *Write this idea as an issue in the Token Lens repository.*

| Label | Meaning |
| --- | --- |
| `idea` | A proposal. Opinions and facts are welcome |
| `ready` | Agreed. Anyone can start |
| `good first issue` | Small and well described |
| `bug` | Something is broken |

## No paid offers

Token Lens is made by volunteers and has no budget. Please don't offer paid work in issues, comments or pull requests: no commissions, quotes, bounties or payment addresses. Such offers are declined and may be hidden. If you want to help for free, you are welcome, whether it is one corrected word or a whole feature.

## What happens to your change

GitHub builds the app and runs every test. The maintainer reads the change and merges it. A few minutes later it is a new build, and Token Lens offers it to everyone under **Settings › General**.

[AGENTS.md](AGENTS.md) has the rules for writing code, [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) explains how the app is built. What you contribute is published under the [MIT License](LICENSE).
