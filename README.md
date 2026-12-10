<div align="center">

<img src="docs/images/icon.png" width="96" alt="Switchboard app icon">

# Switchboard for macOS

**Run a team of AI agents on your own machines, and keep an eye on all of them from your Mac.**

A native SwiftUI app for macOS 26, with Liquid Glass and the Mac conventions you expect.

[Download](#download) · [Features](#what-it-does) · [Build from source](#build-from-source) · [Differences from Linux](#differences-from-the-linux-app) · [Server and docs](https://github.com/Sh1d0w/switchboard-core)

![macOS 26](https://img.shields.io/badge/macOS-26%2B-black?logo=apple)
![Swift](https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white)
![Universal](https://img.shields.io/badge/Apple%20silicon%20%2B%20Intel-universal-blue)
![Client API](https://img.shields.io/badge/client%20API-level%202-6f42c1)
![MIT licence](https://img.shields.io/badge/licence-MIT-green)

</div>

<img src="docs/images/dashboard.png" width="100%" alt="The Switchboard Dashboard on macOS: the sidebar lists the projects Booking site, Infra and Mobile app; counters show 0 working, 0 need you, 0 queued, 3 idle; panels for On it now, Needs you, Tasks in flight, the machine pool with this machine's CPU, memory and disk, upcoming automations, pull requests and today's cost.">

You tell a project's **coordinator** what you want. It plans the work and hands it to
**agents**, each in its own container on its own branch, on whichever model suits the job:
Claude, a model on your own GPU, anything with an OpenAI-compatible API. They run in parallel,
open draft pull requests, and ask you when they need a decision. Nothing merges without you.

This repository is the Mac app. It has feature parity with the
[Linux desktop app](https://github.com/Sh1d0w/switchboard) and talks to the same server,
[switchboard-core](https://github.com/Sh1d0w/switchboard-core), through its documented client
contract (API level 2, and level 1 servers too). The Android app is
[on Google Play](https://play.google.com/store/apps/details?id=com.beyondrealitystudio.switchboard).

## What it does

### See every agent at once

The **Dashboard** (⇧⌘H) shows what is running, who is waiting on you, each agent's task list,
your machines and today's spend. Questions and approvals land in one inbox (⌘I), and in
Notification Center when the app is in the background.

### Memory your agents share

<img src="docs/images/memory.png" width="100%" alt="A project chat on the model qwen4-35b with the Memory inspector open beside it, showing the note notes/testing.md rendered as markdown: run npm test before every push, the Safari 17 date picker polyfill, and where the seed data lives.">

Each project keeps what its agents learned in plain markdown: a `RULES.md` every agent follows,
and notes and decisions that come up when a message is about them. Read, search and edit them
in the inspector next to the chat.

### Skills: ways of working, written down

<img src="docs/images/skills.png" width="100%" alt="The Skills inspector: the project's own skills /booking-tests and /release with their descriptions and arguments, then built-in skills such as /bootstrap, /code-review, /design-canvas, /documents, /graphics and /html-artifact.">

`/release`, `/code-review`, `/design-canvas`: instructions any agent loads when a task
matches, or that you start yourself by typing `/name` in the composer.

### Automations

<img src="docs/images/automations.png" width="100%" alt="The Automations editor: Nightly dependency check and Monday changelog on the left; on the right the selected automation's instructions, project, model (Project default, qwen4-35b), and a daily schedule at 02:00 Europe/Sofia with the next three run times.">

"Every night at 2, update the dependencies and open a draft PR if the tests pass": scheduled
runs with their own model, permissions and run history (⇧⌘T).

### Any model, and the keys stay on the server

<img src="docs/images/settings.png" width="100%" alt="Settings, Models pane: a self-hosted provider named Home GPU with one model, the Advisor (second opinions) setting, Memory search by meaning, and tabs to add a Self-hosted, Anthropic, OpenAI, Google or OpenRouter provider.">

Anthropic, OpenAI, Google, OpenRouter, or your own server (vLLM, llama.cpp, Ollama). Switch a
chat's model with ⌘K; an agent on a small local model can ask a bigger one for a second
opinion. Containers have no network of their own: model calls and the web go through the
server, which adds the keys and applies each project's rules.

### And the rest

- **Changes, pull requests and review** in the inspector: diffs with inline comments, and push
  or open a pull request from the chat.
- **Artifacts:** plans, documents, HTML pages and design canvases, shown in a locked-down
  sandbox. ⇧⌘F searches them all.
- **Machines:** the pool's machines with their load and storage, and tidying them up.
- **Backups and restore**, connections (MCP servers), web search, usage and export.
- **Feels like a Mac app:** a sidebar and an inspector, the Settings window (⌘,), Project
  Settings (⌥⌘,), SF Symbols, light and dark mode, and ⌘/ for every shortcut.

## Download

Each push to `master` builds the app in GitHub Actions (`.github/workflows/build.yml`). The zip
is attached to the workflow run under **Artifacts**. Tagging a version
(`git tag v1.0.0 && git push --tags`) publishes a GitHub Release with `Switchboard-<version>.zip`
and its SHA-256.

The build is universal (Apple silicon and Intel) and needs macOS 26 or later. It's signed and
notarized when the repository has these secrets:

| Secret | What |
|---|---|
| `MACOS_CERT_P12` | A Developer ID Application certificate with its key, exported as .p12, then base64 |
| `MACOS_CERT_PASSWORD` | The .p12's password |
| `MACOS_SIGN_IDENTITY` | e.g. `Developer ID Application: Your Name (TEAMID)` |
| `NOTARY_KEY_ID`, `NOTARY_ISSUER`, `NOTARY_KEY_P8` | An App Store Connect API key (the .p8's contents) for `notarytool` |

Without the secrets the app is ad-hoc signed, and macOS blocks it the first time it opens. To
allow it, open the app, then go to System Settings → Privacy & Security and click
**Open Anyway**. Or run `xattr -dr com.apple.quarantine /Applications/Switchboard.app`.

## First run

Switchboard needs a running switchboard-core server: on any Linux box reached over Tailscale or
another mesh, or on this Mac in Docker or a VM. Open the app, choose
**I already have one running**, and enter its address. The "No server yet?" card has the setup
command and links to the guides.

## Build from source

Needs Xcode 26 or later.

```sh
bin/build            # release build → build/Switchboard.app (ad-hoc signed)
UNIVERSAL=1 bin/build && bin/package   # universal build, zipped (what CI ships)
bin/build debug      # debug build
bin/run              # build and open it
SB_ADDR=http://127.0.0.1:7777 bin/run   # point it at a server (overrides the saved one)
swift test           # unit tests
```

Copy `build/Switchboard.app` to `/Applications` to install it. Notifications need the app
bundle, so `swift run` alone won't post them.

### How it's built

| Area | Where |
|---|---|
| Networking: address rules, plain-http-only-over-a-mesh check (routing table read via `PF_ROUTE`), no proxies, no redirects, SSE stream | `Sources/Switchboard/Net` |
| Models (a dynamic `JSON` plus typed structs), hex colours | `Sources/Switchboard/Model` |
| Transcript: a pure function of the stored events plus a live overlay (deltas, running tools, thinking); tidy and debug views, narration folding | `Sources/Switchboard/Transcript` |
| State: one `@Observable` store, the event handler, chat sessions, the sidebar tree, notifications | `Sources/Switchboard/Store` |
| Views: sidebar, chat, composer, cards, dock panels (an inspector), Dashboard, Needs you, Settings, artifacts, onboarding | `Sources/Switchboard/Views` |

The narration rules, hex colour rules and number formats are tested against the same case
tables as the desktop's tests (`Tests/SwitchboardTests`).

## Differences from the Linux app

See [PARITY.md](PARITY.md) for each feature. In short:

- **Mac conventions.** ⌘ replaces Ctrl in every shortcut. Settings is the app's Settings
  window (⌘,), and Project Settings is ⌥⌘,. SF Symbols replace the Lucide icons. Light and dark
  follow the system, and the dock's panels are a trailing inspector.
- **No local `swbctl`.** No macOS build of `swbctl` exists. So the desktop's "On this computer"
  server and its SSH setup of servers and pool machines aren't here: connect to a server you
  already run. PARITY.md says how Update server is handled.

## Documentation

The user guide, the client contract and the feature inventory live with the server, in
[switchboard-core's docs](https://github.com/Sh1d0w/switchboard-core/blob/main/docs/site/index.md).

## Licence

[MIT](LICENSE).
