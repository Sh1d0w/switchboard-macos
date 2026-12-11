# Parity with the Linux desktop app

This file maps the desktop app's features (`features.md` in switchboard-core) to this Mac app.

- **Done:** behaves as the desktop does, following the client contract.
- **Adapted:** the same feature, done the Mac way.
- **Not done:** missing, with the reason.

## Connecting and the server

| Feature | Status |
|---|---|
| Server address rules, mesh check, no proxy, no redirects, Host header (SRV-009) | **Done.** The address rules match the contract. Plain http goes only to private addresses, and only when the macOS routing table sends that address through a tunnel interface (utun, wg, …); the app re-checks this every second. It never uses a proxy and never follows a redirect. Tests cover the rules, and one runs against a live server. |
| Startup, event stream, reconnect, API level checks | **Done.** `SB_ADDR` overrides the saved server, as on the desktop. |
| Welcome: connect to a running server (SRV-001) | **Adapted.** "I already have one running" is the main path. A "No server yet?" card gives the setup command and links to the guides. |
| SSH setup of a server or pool machine (SRV-002, SRV-003) | **Done, natively.** No macOS `swbctl` needed. **Server:** the Welcome screen's "Set one up over SSH" checks the computer (`uname`), downloads the pinned release here and checks its SHA-256, copies it there over the SSH session (checked again there), and runs `swbctl setup server --here --network … --json --schema 1` there, following the setup protocol: checklist, sudo password as a stdin line, Tailscale sign-in link, Tailnet Lock command, result → Connect. **Machine:** Settings → Machines → "Set Up over SSH" runs the server's own install command there as a script on stdin with the token in its environment; the installer's own checks (Docker, Docker access, systemd) come back as advice with the command to run. Unlike the desktop, it doesn't install Docker or join Tailscale on a new machine (swbctl only does that from a computer with swbctl). "On this computer" stays out: the server doesn't run on macOS. |
| Restore from a backup into a new server (BACK-002) | **Adapted.** It restores into a server that's already running, entirely over the API. |
| Update server (SRV-005, 010, 014) | **Done, natively.** The app fetches the pinned release's manifest and checks its Ed25519 signature against core's release keys (pinned in the app). It then checks the binary's SHA-256 and size against the desktop's `swbctl.lock` pins, uploads it and waits for the new version. This was tested end to end: rc.3 → rc.4. The "server too old" screen offers it too. A new release means updating `ReleasePin`. |

## Sidebar, Dashboard, Needs you

| Feature | Status |
|---|---|
| Sidebar tree: projects A–Z, main chat, agents, pending spawns, archive with search, delete archived | **Done.** Two-step archive and delete as on the desktop. |
| Dashboard (CHAT-011) | **Done.** The app opens on it, as the desktop does. The scope picker is a native menu. |
| Needs you (NOTIF-001/002/003) | **Done.** A toolbar popover (⌘I) reusing the chat's question and approval cards. It doesn't yet open scrolled to one item. |
| Notifications: needs you, agent finished, chime, dock badge (NOTIF-005) | **Done.** Through macOS notifications. |

## The chat

| Feature | Status |
|---|---|
| Transcript: every event type, tidy and debug views, work rows, narration folding | **Done.** Tested against the contract's narration table and the desktop's own "narrated turn" test. |
| Composer: queue, send now (⌘↩), new line (⇧↩), attachments, paste, grants, `/` actions and skills, `@model` mentions, `#` artifact links | **Done.** |
| Large files: chunked, resumable uploads (COMP-013) | **Done.** Limits from `/uploads/limits` (20 MB and "Update the server" on an older one), 8 MB chunks read from disk, one upload at a time, resume after a drop or restart, 507 final, cancel deletes. |
| Hex colour swatches and `@color` | **Done.** Swatches in messages and agent markdown, with click to copy. The colour picker is a popover with the system colour panel, a hex field and recent colours. **Adapted:** the composer shows no swatch while you type; macOS text fields can't draw one. |
| Code blocks: highlight, copy, wrap, fold past 20 lines, long-line cut | **Done.** |
| Questions, approvals (git, MCP, skill), staged diffs | **Done.** |
| Pictures, lightbox, PDFs with page comments, media | **Done.** |
| Model picker (⌘K), effort, context gauge, timers, Mark done, stop / stop tree | **Done.** |
| Consult agents | **Done.** |
| Link rules (artifact:, thread:, http(s), mailto; no userinfo) | **Done.** Every link click goes through the app's checks, including in selectable text. |

## The dock

| Feature | Status |
|---|---|
| Dock row (CHAT-012) | **Done.** Pills under the header in every chat (the coordinator's lean set), each with its live state; a pill or ⇧⌘D/P/A/M/K opens its view over the window as a sheet. Narrow forms drop words, then scroll. **Not done:** the accent flash when Changes' numbers move after a turn. |
| Tools pill (MCP-017) | **Done.** Count, red or yellow alert, unplugged without network; its list under the pill leads to the project's Network & tools. |
| Overview (CHAT-017) | **Done.** A column beside orchestrator chats only (⇧⌘O or the toolbar button hides it). No arrow-key navigation. |
| Changes and review (CHG-001/002) | **Done.** Line comments, threads, drafts, send review, allow push or PR. A press on the line numbers comments on the line, and a drag across them selects lines (Shift extends from the cursor); the box opens on release and takes the keyboard. The diff has the keys when Changes opens: ↑/↓ or K/J move a line cursor, Shift with them selects lines, Return or C comments, N / P go to the next / previous comment (wrapping). Esc takes one step back each time: the comment box (asking once when it holds text), then the cursor and selection, then Changes. **Adapted:** the files stay above the diff, not in a column beside it. |
| Memory (MEM-001) | **Done.** |
| Skills, import (SKILL-002/006) | **Done.** A skill's individual files can't be opened yet. |
| Pull requests (GIT-010) | **Done.** |
| Artifacts list | **Done.** |

## Artifacts

| Feature | Status |
|---|---|
| Viewer (ART-002/003/006/007/009) | **Done.** A sheet with versions, edit and save (⌘S), delete. HTML and mermaid run in a locked-down WKWebView: the contract's CSP, every request blocked, no navigation away, and WebRTC off. A test confirms a hostile page can't reach the network. |
| Browser (ART-004) | **Done.** Search, filters, sort, multi-select and delete. |
| Canvas comments (ART-008), download (ART-012), copy as image (ART-013) | **Done.** |
| `@model` in a canvas comment (ART-014) | **Done.** `@` in the comment pop-up opens the composer's model list (the same trigger rules, grouped by account, filtered by every word, a model that can't run an agent dimmed with why, ↑/↓, Return or Tab, Esc closes the list only) with what a mention does where the comment goes. The token is kept whole (Backspace takes it out), stays with the part's draft away and back, and goes as the message's `mentions`; two models outside a coordinator are refused with the server's words and both tokens kept. A token whose model is gone stops the send: "A mentioned model is gone: replace it to send". **Adapted:** the list is in the pop-up above the field, and tokens aren't styled in the field. |
| Video artifacts (ART-015) | **Done.** A `video` artifact (manifest `sbvideo` 1) opens a player in the artifact view. The review copy streams to a file (resuming with `Range`, checked against its hash) and plays from there, with frame-exact steps (`,` and `.` land on k/fps; Alt+←/→ step versions), speeds that keep the pitch, chapters, and what the agent says about the version (summary, changes, checks; shown as plain text). The version stepper keeps the time. A newer version waits behind "Version N is ready", and nothing switches by itself. Downloads: full quality (newest version only), preview copy, captions, this frame. The card shows the poster, length, and "N changes not sent". An invalid manifest shows as text, and a video can't be edited. **Adapted:** F enlarges the picture inside the sheet (the sidebar hides) instead of going full screen. |
| Video review notes (ART-016) | **Done.** Notes are made with Point or Area marks and an In/Out range, and kept on this Mac per version until sent. They can be changed, reordered, deleted with undo, and stepped through with `[` and `]`. Send uploads `review-<id8>-vN.sbnotes.json`, then posts the message with grants off and a `vr-` client id reused on retry. Each version's notes are sent from that version; notes left on an older one say "the agent will match them to the newest". Notes added during a send stay. **Adapted:** The note field has the same `@model` list as a canvas comment; each note keeps its tokens, and the review sends them merged (each once, at most 10) as `mentions`. The message goes to the video's chat, else the open chat in the same project. The file and message match the shared fixture byte for byte (Tests/…/Fixtures/video-notes). Notes are kept only on the newest version. In the transcript, the file shows as a "N changes · version N" chip that opens that version. Words typed but not added are kept too. The mouse on the video and the scrubber is taken in AppKit, so the first click counts even when the window isn't active. |

## Projects and automations

| Feature | Status |
|---|---|
| Project settings (PROJ-001..006) | **Done.** All sections, secrets, image build and log, two-step delete. |
| Project connected tools (MCP-005) | **Partly done.** An on/off switch for each server; signing in and choosing tools are in Settings → Connections. |
| Automations (AUTO-001..007, 010) | **Done.** |
| Automation review from an approval, restore a deleted one (AUTO-008) | **Done.** The agent's proposal is a card in its chat: create or change, the changed fields old → new (old instructions struck through), the timetable with zone and next run, the other settings as chips, the instructions folded at 8 lines, the reason, and whether its runs may push. **Approve**, **Review in Editor** (Automations opens on the proposal as an unsaved draft, the permissions staying the user's; saving it answers the agent) and **Decline**; resolved: Approved, Declined, "You saved your own version", "Not saved: it changed after the agent asked", with Open automation. The inbox, the dashboard and the dock name it "Approve automation: <Name>". A pause or delete by the agent is a row with its reason and Resume or Restore (while still paused or gone), then "Resumed" or "Restored, paused". |

## Settings

| Feature | Status |
|---|---|
| Models and providers, OpenRouter sign-in, service tier, advisor, memory search | **Done.** |
| Git connections (GitHub App and token, GitLab), repository policy | **Done.** |
| Connected tools (MCP), with OAuth sign-in | **Done.** |
| Web search, Chat, Notifications, Server, Machines, Backups, Usage, Export | **Done.** |

## Mac conventions used instead of the desktop's

- **Shortcuts.** ⌘ replaces Ctrl:
  - ⌘, opens the app's Settings; ⌥⌘, opens Project Settings.
  - ⌘K switches model; ⌘. stops; ⇧⌘. stops with agents.
  - ⌘I opens Needs you; ⇧⌘H the Dashboard; ⇧⌘T Automations; ⇧⌘F the artifacts browser.
  - ⌥⌘↑ and ⌥⌘↓ go to the previous and next chat; ⌘/ shows Help.
- **Icons.** SF Symbols replace the Lucide icons.
- **Look.** Light and dark mode follow the system. Floating controls use Liquid Glass.
- **Settings.** A standard Settings window with a sidebar.
- **Sheets.** Modal tasks (project settings, automations, artifacts) open as sheets.

## Review

Four independent reviews (network/store, chat, security, settings/dock) found 51 issues. All are fixed.

Not checked on screen yet:
- In the `@` list of a canvas comment or video note, the note shown when the comment goes to a coordinator. The scratch server has no coordinator artifact.
- A first click with a real pointer on the Changes line numbers while the window is inactive. Only events sent inside the app were used; the pickers and Changes keys were checked the same way.
- The event stream staying up past 10 minutes.
- The CI workflow on a GitHub `macos-26` runner.
