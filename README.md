# Switchboard for macOS

A native macOS client for [Switchboard](https://github.com/Sh1d0w/switchboard-core), written in SwiftUI, with feature parity with the Linux desktop app ([Sh1d0w/switchboard](https://github.com/Sh1d0w/switchboard)). It talks to a Switchboard server through the documented client contract (`docs/site/reference/client-contract.md` in switchboard-core), at API level 2. It also works with servers at level 1.

It requires macOS 26 (Liquid Glass) and Xcode 26 or later.

## Download

Each push to `main` builds the app in GitHub Actions (`.github/workflows/build.yml`). The zip is attached to the workflow run under **Artifacts**. Tagging a version (`git tag v1.0.0 && git push --tags`) publishes a GitHub Release with `Switchboard-<version>.zip` and its SHA-256.

The build is universal (Apple silicon and Intel). It's signed and notarized when the repository has these secrets:

| Secret | What |
|---|---|
| `MACOS_CERT_P12` | A Developer ID Application certificate with its key, exported as .p12, then base64 |
| `MACOS_CERT_PASSWORD` | The .p12's password |
| `MACOS_SIGN_IDENTITY` | e.g. `Developer ID Application: Your Name (TEAMID)` |
| `NOTARY_KEY_ID`, `NOTARY_ISSUER`, `NOTARY_KEY_P8` | An App Store Connect API key (the .p8's contents) for `notarytool` |

Without the secrets the app is ad-hoc signed, and macOS blocks it the first time it opens. To allow it, open the app, then go to System Settings → Privacy & Security and click **Open Anyway**. Or run `xattr -dr com.apple.quarantine /Applications/Switchboard.app`.

## Build and run

```sh
bin/build            # release build → build/Switchboard.app (ad-hoc signed)
UNIVERSAL=1 bin/build && bin/package   # universal build, zipped (what CI ships)
bin/build debug      # debug build
bin/run              # build and open it
SB_ADDR=http://127.0.0.1:7777 bin/run   # point it at a server (overrides the saved one)
swift test           # unit tests
```

Copy `build/Switchboard.app` to `/Applications` to install it. Notifications need the app bundle, so `swift run` alone won't post them.

## How it's built

| Area | Where |
|---|---|
| Networking: address rules, plain-http-only-over-a-mesh check (routing table read via `PF_ROUTE`), no proxies, no redirects, SSE stream | `Sources/Switchboard/Net` |
| Models (a dynamic `JSON` plus typed structs), hex colours | `Sources/Switchboard/Model` |
| Transcript: a pure function of the stored events plus a live overlay (deltas, running tools, thinking); tidy and debug views, narration folding | `Sources/Switchboard/Transcript` |
| State: one `@Observable` store, the event handler, chat sessions, the sidebar tree, notifications | `Sources/Switchboard/Store` |
| Views: sidebar, chat, composer, cards, dock panels (an inspector), Dashboard, Needs you, Settings, artifacts, onboarding | `Sources/Switchboard/Views` |

The narration rules, hex colour rules and number formats are tested against the same case tables as the desktop's tests (`Tests/SwitchboardTests`).

## Differences from the Linux app

See [PARITY.md](PARITY.md) for each feature. In short:

- **Mac conventions.** ⌘ replaces Ctrl in every shortcut. Settings is the app's Settings window (⌘,), and Project Settings is ⌥⌘,. SF Symbols replace the Lucide icons. Light and dark follow the system, and the dock's panels are a trailing inspector.
- **No local `swbctl`.** No macOS build of `swbctl` exists. So the desktop's "On this computer" server and its SSH setup of servers and pool machines aren't here: connect to a server you already run (any Linux box, over Tailscale or another mesh, or on this Mac in Docker or a VM). PARITY.md says how Update server is handled.
