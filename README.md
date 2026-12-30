<div align="center">

<img src="docs/images/icon.png" width="96" alt="Switchboard app icon">

# Switchboard for macOS

**Run a team of AI agents on your own machines, and keep an eye on all of them from your Mac.**

A native SwiftUI app for macOS 26, with Liquid Glass and the Mac conventions you expect.

[Download](#download) · [Features](#what-it-does) · [Build from source](#build-from-source) · [Differences from Linux](#differences-from-the-linux-app) · [Server and docs](https://github.com/Sh1d0w/switchboard-core)

![macOS 26](https://img.shields.io/badge/macOS-26%2B-black?logo=apple)
![Swift](https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white)
![Universal](https://img.shields.io/badge/Apple%20silicon%20%2B%20Intel-universal-blue)
![Client API](https://img.shields.io/badge/client%20API-level%206-6f42c1)
![MIT licence](https://img.shields.io/badge/licence-MIT-green)
[![Sponsor](https://img.shields.io/github/sponsors/Sh1d0w?style=flat-square&logo=githubsponsors&logoColor=white&label=sponsor&color=ea4aaa)](https://github.com/sponsors/Sh1d0w)

</div>

<img src="docs/images/chat.png" width="100%" alt="The Booking site coordinator chat on macOS. The sidebar lists three projects and their agents: Speed up availability (needs you), Fix the Safari date picker (done) and Booking e2e suite (working) under Booking site; a Terraform 1.9 upgrade chat under Infra; Push notifications (needs you) under Mobile app. The chat shows the coordinator's plan, then a card for each agent it started: the backend agent at step 2 of 4 waiting on a question, the frontend agent done and reported back, and the tests agent working. The Plan popover is open with 2 of 5 tasks done.">

You tell a project's **coordinator** what you want. It plans the work and hands it to
**agents**, each in its own container on its own branch, on whichever model suits the job:
Claude, a model on your own GPU, anything with an OpenAI-compatible API. They run in parallel,
open draft pull requests, and ask you when they need a decision. Nothing merges without you.

This repository is the Mac app. It has feature parity with the
[Linux desktop app](https://github.com/Sh1d0w/switchboard) and talks to the same server,
[switchboard-core](https://github.com/Sh1d0w/switchboard-core), through its documented client
contract (API level 6, and servers from level 1 up). The Android app is
[on Google Play](https://play.google.com/store/apps/details?id=com.beyondrealitystudio.switchboard).

## What it does

### See every agent at once

<img src="docs/images/dashboard.png" width="100%" alt="The Dashboard, with a card per project. Booking site asks when an index migration may run, with the answers Tonight at 02:00, Now and Something else; below it, Fix the Safari date picker has a Review and Merge button and Booking e2e suite is being worked on. Mobile app asks whether to bump the minimum iOS version. Infra has the Terraform 1.9 upgrade ready to merge. At the top: $1.21 spent today, and a switch between All and Needs you (2). The sidebar has Dashboard, Operator, Automations and the three projects.">

The **Dashboard** (⇧⌘H) has a card per project, the one that needs you first: questions you can
answer on the spot, requests ready to merge, new results and what is being worked on, with your
agents' feed beside them. **Needs you** (⌘I) shows everything that waits in full, and it reaches
Notification Center when the app is in the background.

Each project has a **Work** tab: every piece of work with its outcome, proof, pull requests and
who checked it, new until you've looked.

<img src="docs/images/work.png" width="100%" alt="The Work tab of Booking site: on the left its work in groups (Needs you, Ready to merge, Working); on the right the selected one, Fix the Safari date picker: its outcome, pull request #128 with its checks passing and a Review and Merge button, what changed (the cause, the fix and the test), and what is new.">

### Set up a server from your Mac

<img src="docs/images/welcome.png" width="100%" alt="The Welcome screen: three choices (Set one up over SSH, recommended; Connect to my server; Set it up by hand). Set one up over SSH is selected, with a field for the SSH address, the network picker (Tailscale, Headscale or Own mesh) on Tailscale, and a Set Up Server button.">

Give it a Linux computer you can SSH into and it does the rest. It downloads the pinned
`swbctl` release, checks its SHA-256 on your Mac and again over there, installs Docker, git and
the network if they're missing, and starts the server as a service. While it works you see a
live checklist, and it stops to ask when it needs something: the sudo password, a Tailscale
sign-in, or a Tailnet Lock signature. When it's done, one click connects. Adding a machine to
the pool works the same way, from Settings → Machines. If you'd rather do it yourself, **Set it
up by hand** has each step with the commands to copy.

### Memory your agents share

<img src="docs/images/memory.png" width="100%" alt="The coordinator chat with the Memory inspector beside it, showing the note notes/testing.md rendered as markdown: run npm test before every push (the e2e suite needs npm run e2e), Safari 17 date pickers need the polyfill in src/polyfills/date.ts, and seed data lives in fixtures/bookings.json.">

Each project keeps what its agents learned in plain markdown: a `RULES.md` every agent follows,
and notes and decisions that come up when a message is about them. Read, search and edit them
in the inspector next to the chat.

### Skills: ways of working, written down

<img src="docs/images/skills.png" width="100%" alt="The Skills inspector beside the coordinator chat: the project's own skills /booking-tests and /release (which takes an optional version, such as 2.4.0), then built-in skills including /bootstrap, /code-review, /design-canvas, /documents, /graphics and /html-artifact, each with what it does and its arguments.">

`/release`, `/code-review`, `/design-canvas`: instructions any agent loads when a task
matches, or that you start yourself by typing `/name` in the composer.

### Automations

<img src="docs/images/automations.png" width="100%" alt="The Automations editor over the coordinator chat: Nightly dependency check and Monday changelog for Booking site on the left, each with its schedule and next run; on the right the selected automation, which is on, with Run now: its instructions (update the dependencies, run the tests, and open a draft pull request if they pass), the project, the model (project default, qwen4-35b), and a daily schedule at 02:00 Europe/Sofia with its next three runs.">

"Every night at 2, update the dependencies and open a draft PR if the tests pass": scheduled
runs with their own model, permissions and run history (⇧⌘T).

### Any model, and the keys stay on the server

<img src="docs/images/settings.png" width="100%" alt="Settings, in the style of System Settings: a sidebar of coloured icons (Models, Connections, Web search, Chat, Archived chats, Notifications, Operator; Security, Server, Machines, Docker &amp; devices, Backups, Usage, Export). The Models pane lists three providers: Personal, a Claude subscription, with its token set; Work, the Anthropic API, with its key set; and Home GPU, a self-hosted server. Below are Memory search by meaning, and tabs to add a Self-hosted, Anthropic, OpenAI, Google or OpenRouter provider.">

Anthropic (with an API key or your Claude subscription), OpenAI (with an API key or your ChatGPT
plan), Google, OpenRouter, or your own
server (vLLM, llama.cpp, Ollama). Switch a
chat's model with ⌘K; a project can name its own planner, advisor, tester and
reviewer models. Containers have no network of their own: model calls and the web go through the
server, which adds the keys and applies each project's rules.

### And the rest

- **Pull requests and review:** diffs with inline comments, the conversation on the request,
  push or open one from the chat, and merge it at the head you saw.
- **Operator** (⇧⌘O), the server's own assistant over every project: it reads, takes files, and
  proposes changes and work for you to approve.
- **Artifacts:** plans, documents, HTML pages and design canvases, shown in a locked-down
  sandbox. ⇧⌘F searches them all.
- **Machines:** the pool's machines with their load and storage, and tidying them up.
- **Backups and restore**, connections (MCP servers), web search, usage charts, archived chats and export.
- **Feels like a Mac app:** a sidebar and an inspector, the Settings window (⌘,), Project
  Settings (⌥⌘,), ⌘E to go to any coordinator or agent, ⌘P for the project's actions, SF Symbols,
  light and dark mode, and ⌘/ for every shortcut.

## Download

Releases are on the [Releases page](https://github.com/Sh1d0w/switchboard-macos/releases):
`Switchboard-<version>.zip` and `SHA256SUMS`. They're cut by hand with **Actions → Release →
Run workflow** (`.github/workflows/release.yml`), the same flow as the Linux app's:
[docs/RELEASING.md](docs/RELEASING.md). Each push to `master` also tests and builds the app
(`.github/workflows/build.yml`); that zip is attached to the run under **Artifacts**.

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

Switchboard needs a switchboard-core server, on a Linux computer with systemd (a home server,
a VM or a cloud box) reached over Tailscale, Headscale or another mesh. On the Welcome screen:

- **Set one up over SSH** (recommended) installs it for you on a computer your SSH key can reach.
- **Connect to my server**, if one is already running: enter its address.
- **Set it up by hand** shows where to download `swbctl`, how to check it, and the command to run.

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
- **No local `swbctl`.** No macOS build of `swbctl` exists, and the server doesn't run on macOS,
  so there's no "On this computer" server. Setting up servers and pool machines over SSH is
  done natively: the app copies the pinned Linux `swbctl` there and runs it. One gap: on a new
  pool machine it doesn't install Docker or join Tailscale for you; it shows the commands
  instead.

## Documentation

The user guide, the client contract and the feature inventory live with the server, in
[switchboard-core's docs](https://github.com/Sh1d0w/switchboard-core/blob/main/docs/site/index.md).

## Licence

[MIT](LICENSE).

<div align="center">

<br>

**If Switchboard saves you a few hours, a star helps others find it,<br>and [sponsoring](https://github.com/sponsors/Sh1d0w) keeps it going.**

</div>
