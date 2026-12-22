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
| Restore from a backup into a new server (BACK-002) | **Adapted.** It restores into a server that's already running, entirely over the API. On a 1.14 server it first claims it with the bootstrap secret (or pairs with a code if it has devices), asks for the vault key (the exported .sbvk file or the key typed), and when the key doesn't open the backup shows the desktop's screen: change the key, or restore without credentials. A token the restored server no longer knows asks to pair again. |
| Device auth (SRV-016) | **Done.** Every request carries this Mac's device token (`sbd_…`), kept per server in a 0600 file in Application Support. A locked server shows "Claim this server" (bootstrap secret); one with devices, or a revoked token, shows the pairing screen. A grace banner offers Enforce now. Guarded changes (409 `confirm_required`) open a floating confirm dialog above any window: confirm with the bootstrap secret, or ask another Owner device and wait for its answer; the change then goes once. Other Owner devices' requests come up as an approval panel with a notification (the `auth_confirmation` event, re-read every 30 s). Settings → Security: mode, this device (sign out, or forget it here on a network error), devices (rename, scope, approve capability, revoke), Add a device (one-time code), recent confirmations, machine tokens (rotate), vault key (export .sbvk 0600, rotate) and the audit log. Backups' setup has the desktop's third step: download the vault key before turning backups on. Tested against a fresh 1.14.0 server: claim, a confirm by secret, a card approved on a second device, a denied request, a revoke, and backup → restore with no, a wrong, and the right vault key. |
| Update server (SRV-005, 010, 014) | **Done, natively.** The app fetches the pinned release's manifest and checks its Ed25519 signature against core's release keys (pinned in the app). It then checks the binary's SHA-256 and size against the desktop's `swbctl.lock` pins, uploads it and waits for the new version. This was tested end to end: rc.3 → rc.4. The "server too old" screen offers it too. A new release means updating `ReleasePin` (now 1.14.0, as the desktop pins). On a server with `update_one_confirm` the two uploads are staging and the install is the one confirmation: its body names the staged files' SHA-256s, so a card another Owner approves covers exactly those bytes (`staged_changed` otherwise); an older server's upload cards say which file they are for. Tested against a 1.14.0 server under device auth: one confirmation, then the signed 1.14.0 installed and answering. |

## Sidebar, Dashboard, Needs you

| Feature | Status |
|---|---|
| Sidebar tree: projects A–Z, main chat, agents, pending spawns, archive with search, delete archived | **Done.** Two-step archive and delete as on the desktop. |
| Dashboard (CHAT-011) | **Done.** The app opens on it, as the desktop does. The scope picker is a native menu. Three tiles: Need you (by kind: approvals, questions, sign-ins, notices), At work (and how many are queued) and Done today (with the scope's cost and tokens). Moving now lists the chats at work, then queued, then any with steps left, newest first, then automations whose last run failed, topped up with what finished today. Beside it Needs you (with approval requests put off with Later) and Machines, one row each (chats and what runs there, then CPU · RAM · disk, a reading in trouble in red; disk low below the server's 15% floor). Then Pull requests and Today. Today counts every token, the cache included (in · cached · out); today's usage is read again 1.5 s after a chat changes and every 30 s. A server without the feed gets a one-line notice. Settings → Usage opens on today and shows the total tokens. |
| Dashboard feed (CHAT-021) | **Done.** A Feed card beside Moving now, both 440 pt tall and scrolling inside themselves (Feed, Moving now and the right column side by side from 1200 pt; stacked below that). Needs a look, Pinned, then a day each, unread first; read items fold to one line; markdown bodies with tables, labels, a reminder's due time (red once late), Open the report / Open the link; pin, mark read and dismiss on hover (and as accessibility actions), with Undo in the toast; All / Unread, Mark all read, Older. `feed` events patch it live; a reconnect reloads it. Gated on `/whoami`'s `feed`: an older server gets "The feed needs a newer server" and no request. |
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
| Network access request card (NOTIF-006) | **Done.** The host from the server's `ask.network` sits above the question, in the chat and in Needs you; the three options are the usual choice rows. |
| Waiting for the model (CHAT-018) | **Done.** A chat whose model can't be reached reads "waiting for the model" (sidebar, pill "Waiting", agent cards, overview), not failed; its transcript line is muted with an unplug icon. Its notification waits: "<chat> failed · Its model couldn't be reached" comes only if the wait ends in failure. |
| A running command's time (CHAT-019) | **Done.** The working row and the indicator say "Running `bin/test --all` · 2m 10s", ticking by the server's clock; a chat opened mid-command shows it from the record. |
| Send now waits for a command (CHAT-014) | **Done.** Send now asks with `defer`; when a command is running, the transcript says "Your message reaches the agent when its command ends: …" with **Interrupt anyway** while the message is still queued. |
| One-row chat header (CHAT-020) | **Done.** Crumb, status pill (a word; the step, command or activity in its tooltip), speed readout with the context panel on hover, automation chip, the chat's views as icons with their counts (Changes, Pull requests, Artifacts), Stop, gear and a ••• menu (Memory, Skills, Connected tools, this chat, where it runs). A tight form drops the timers into the menu and words from chips when the window is narrow. The model and its effort are in the composer's tools row (beside Attach): the one model control, ⌘K opens the same picker. |
| Plan ribbon (PLAN-001) | **Done.** Above the composer: a ring, the current step and "Step 3 of 4 · 1 dropped" (an agent team's: "2 of 3 agents done"). A click opens the stepper as a popover: a segmented bar, done steps muted, the current one lit ("now"), dropped ones folded behind one line; rows animate as the list changes. |
| One-line agent and pull request rows | **Done.** An agent the chat started is one line: state, title, and its steps and current step while it works, "reported · model" when it's back, Mark Done on hover; the task, model and price in its tooltip. Pull request and push rows are one line (#number, title, by whom, state chips, Copy link on hover), and rows next to each other join into one card. |
| A start shows its steps (CHAT-016) | **Done.** Including a machine copying the project's repositories: "Copying repositories 7/21" in the pill's tooltip, and in the card "7 of 21 repositories · 92 MB" with a bar and the once-only note. |
| Pictures, lightbox, PDFs with page comments, media (TRANS-005) | **Done.** A picture takes its room from the event's `w` and `h` before it loads. In the viewer a click on the picture folds the bars and arrows away and back (a double click still zooms). An agent's video shows its `poster` in the video's shape until a tap loads it, then plays in place (AppKit's player); **Download** saves it and **Enlarge** plays it large from where it was: Space, ←/→ 5 s, F fills the screen, Esc closes and gives the screen back. |
| Model picker (⌘K), effort, context gauge, timers, Mark done, stop / stop tree | **Done.** |
| Consult agents | **Done.** |
| Link rules (artifact:, thread:, http(s), mailto; no userinfo) | **Done.** Every link click goes through the app's checks, including in selectable text. |

## The dock

| Feature | Status |
|---|---|
| Chat views (CHAT-012) | **Done.** In the header's row as flat icons with their live state (Changes, Pull requests, Artifacts; the coordinator's lean set); a pill or ⇧⌘D/P/A/M/K opens its view over the window as a sheet. Memory, Skills and Connected tools are in the ••• menu. **Not done:** the accent flash when Changes' numbers move after a turn. |
| Tools pill (MCP-017) | **Done.** Count, red or yellow alert, unplugged without network; its list under the pill leads to the project's Network & tools. |
| Overview (CHAT-017) | **Done.** A column beside orchestrator chats only (⇧⌘L or the toolbar button hides it), with a tab row (Overview, PRs, Artifacts, Memory, with counts) that opens those views. No arrow-key navigation. |
| Changes and review (CHG-001/002) | **Done.** Line comments, threads, drafts, send review, allow push or PR. A press on the line numbers comments on the line, and a drag across them selects lines (Shift extends from the cursor); the box opens on release and takes the keyboard. The diff has the keys when Changes opens: ↑/↓ or K/J move a line cursor, Shift with them selects lines, Return or C comments, N / P go to the next / previous comment (wrapping). Esc takes one step back each time: the comment box (asking once when it holds text), then the cursor and selection, then Changes. **Adapted:** the files stay above the diff, not in a column beside it. The header lists only the repositories the chat changed, one it couldn't read (with its error) and the one picked, as chips with long names cut short while they fit two rows, and past that a dropdown naming the repository and its files. |
| Memory (MEM-001) | **Done.** |
| Skills, import (SKILL-002/006) | **Done.** A skill's individual files can't be opened yet. |
| Pull requests (GIT-010) | **Done.** |
| Artifacts list | **Done.** |

## Artifacts

| Feature | Status |
|---|---|
| Viewer (ART-002/003/006/007/009) | **Done.** A sheet with versions, edit and save (⌘S), delete. HTML and mermaid run in a locked-down WKWebView: the contract's CSP, every request blocked, no navigation away, and WebRTC off. A test confirms a hostile page can't reach the network. |
| Browser (ART-004) | **Done.** Search, filters, sort, multi-select and delete. |
| Canvas comments (ART-008), download (ART-012), copy as image (ART-013) | **Done.** A comment not sent (a failed send, Esc, another artifact meanwhile) waits on its part with a cue on the canvas; one click brings the pop-up back with the comment, why it wasn't sent and Retry. |
| `@model` in a canvas comment (ART-014) | **Done.** `@` in the comment pop-up opens the composer's model list (the same trigger rules, grouped by account, filtered by every word, a model that can't run an agent dimmed with why, ↑/↓, Return or Tab, Esc closes the list only) with what a mention does where the comment goes. The token is kept whole (Backspace takes it out), stays with the part's draft away and back, and goes as the message's `mentions`; two models outside a coordinator are refused with the server's words and both tokens kept. A token whose model is gone stops the send: "A mentioned model is gone: replace it to send". **Adapted:** the list is in the pop-up above the field, and tokens aren't styled in the field. |
| Video artifacts (ART-015) | **Done.** A `video` artifact (manifest `sbvideo` 1) opens a player in the artifact view. The review copy streams to a file (resuming with `Range`, checked against its hash) and plays from there, with frame-exact steps (`,` and `.` land on k/fps; Alt+←/→ step versions), speeds that keep the pitch, chapters, and what the agent says about the version (summary, changes, checks; shown as plain text). The version stepper keeps the time. A newer version waits behind "Version N is ready", and nothing switches by itself. Downloads: full quality (newest version only), preview copy, captions, this frame. The card shows the poster, length, and "N changes not sent". An invalid manifest shows as text, and a video can't be edited. **Adapted:** F enlarges the picture inside the sheet (the sidebar hides) instead of going full screen. |
| Video review notes (ART-016) | **Done.** Notes are made with Point or Area marks and an In/Out range, and kept on this Mac per version until sent. They can be changed, reordered, deleted with undo, and stepped through with `[` and `]`. Send uploads `review-<id8>-vN.sbnotes.json`, then posts the message with grants off and a `vr-` client id reused on retry. Each version's notes are sent from that version; notes left on an older one say "the agent will match them to the newest". Notes added during a send stay. **Adapted:** The note field has the same `@model` list as a canvas comment; each note keeps its tokens, and the review sends them merged (each once, at most 10) as `mentions`. The message goes to the video's chat, else the open chat in the same project. The file and message match the shared fixture byte for byte (Tests/…/Fixtures/video-notes). Notes are kept only on the newest version. In the transcript, the file shows as a "N changes · version N" chip that opens that version. Words typed but not added are kept too. The mouse on the video and the scrubber is taken in AppKit, so the first click counts even when the window isn't active. |

## Projects and automations

| Feature | Status |
|---|---|
| Project settings (PROJ-001..006) | **Done.** All sections, secrets, image build and log, two-step delete. The image says where and how long it was built ("Built on the server · 2 min", "Building on GMKtec M3…"), and "No machine is online. It's built as soon as one is." for a build that waits (PROJ-003, MACH-006). |
| The branch a project works on (GIT-015) | **Done.** A Branch field on each repository row; clearing it sends an empty branch (the default branch); a name the server refuses shows its words. |
| Registry logins (RES-016) | **Done.** Environment → Registry logins, after Secrets: a row per login (host · username) with Remove (Click again), Add (registry, username, a multi-line password or token field; Replace when the registry already has one), the read-only advice and Learn more; a line for each machine the project's chats may run on whose Switchboard is too old to use them. Only on a server that sends `registry_logins`. |
| Project connected tools (MCP-005) | **Partly done.** An on/off switch for each server; signing in and choosing tools are in Settings → Connections. |
| Automations (AUTO-001..007, 010) | **Done.** |
| Automation review from an approval, restore a deleted one (AUTO-008) | **Done.** The agent's proposal is a card in its chat: create or change, the changed fields old → new (old instructions struck through), the timetable with zone and next run, the other settings as chips, the instructions folded at 8 lines, the reason, and whether its runs may push. **Approve**, **Review in Editor** (Automations opens on the proposal as an unsaved draft, the permissions staying the user's; saving it answers the agent) and **Decline**; resolved: Approved, Declined, "You saved your own version", "Not saved: it changed after the agent asked", with Open automation. The inbox, the dashboard and the dock name it "Approve automation: <Name>". A pause or delete by the agent is a row with its reason and Resume or Restore (while still paused or gone), then "Resumed" or "Restored, paused". |

## Docker, devices and the browser

| Feature | Status |
|---|---|
| What a chat runs (RES-002, RES-003) | **Done.** A chip in the chat's header (a spinner while one gets ready, a warning when one failed, the kinds' icons; a coordinator's counts its agents') opens the list: each one's state and clock, what it holds (containers, ports, memory with "nearly full", CPUs, Chrome and its shape, viewers), its disk and what it shares, when and why it stops, and Stop (Click again, saying what stops), Start, Free disk, and Set up again where the machine was the cause; a coordinator's list groups its agents' with Stop all, and "All in this project". The ••• menu has the same list ("Resources · N running"). A row that's no longer reported is dimmed, with no actions. One store keeps a newer event over an older read. |
| First use (RES-004) | **Done.** A card in the chat while one is first made ready on a machine: its steps with their clocks, a download's bytes and bar, the line that says it's once per machine; it shows at once for a download, otherwise after 4 s, and stays 6 s once running. A `resource_note` is a line in the chat with the kind's icon. |
| Settings → Docker & devices (RES-005, RES-012) | **Done.** Shown on a server with chat resources. Browser for agents (the default of projects that follow it), the pinned Chrome, memory and disk per browser and the idle minutes; each machine's state with Set up, Check again (Set up with AppArmor's note on Ubuntu), Try again, Browsers at once and its root with Remove. Android devices: the licence (accepted by Set up), the versions kept ready, the idle minutes, each machine's state. Docker: New machines set it up, each machine's state and its VM image and image cache with Remove / Empty (not while used). |
| A machine that needs the user (RES-006) | **Done.** A `resource` item in Needs you, the dock's list and a notification; Open goes to that machine's view in Settings → Machines, Dismiss. |
| A project's Docker, Android and browser (RES-007..009, RES-017) | **Done.** Project settings → Docker & devices: Docker on, off or the default; Android with its version and device; the browser on, off or the default, its shape and WebGL; how many machines are ready, each machine's readiness with Set up / Check again / Try again, Prepare now, and what runs now with Stop all. |
| A machine's resources (RES-010, RES-011) | **Done.** Settings → Machines: the row says what runs ("2 Docker · 1 browser · 2.4 GB"); its view lists what it can run (and how to fix what it can't), Docker without a VM where there's no KVM, what runs with Stop all, what's kept for every chat with Remove / Empty, the image cache size, and the storage clean-ups for resources' disks. Edit sets Browsers at once. The Overview's coordinator lists what its agents run, and agents' rows show their kinds. |
| Watching and taking control of the browser (RES-018, RES-019) | **Done.** Watch opens a window per chat (Browser · chat): who and which ("Chrome 159 · Desktop · 1280×800 · on …"), how many watch, the address line from the server's record (its title, tabs), the page fitted (never past 2×) with the last click ringed, the action log beside it ("You …", "A viewer …" in a second colour), and a foot with the state, memory, Open chat and Stop browser. Watched only while the window is shown; a lost stream is tried again (1, 2, 4 s); the end's reason in place of the picture with Watch again. Take control (where the machine allows it): the bar "What you type goes to this page and to this chat's agent", Paste, Hand back (or ⌃⌥⎋), back/forward/reload and an address of your own (only http and https, no user or password), the host shown whole; the pointer, wheel, keys (by the physical key; ⌘'s shortcuts go as Ctrl's, the page being Chrome on Linux; ⌘V pastes) and text go as the contract's messages, one at a time, 33 ms apart, moves merged, for the picture shown; a page's dialog answered with OK / Cancel (a prompt's field); a reconnect within 10 s keeps control; closing or minimising the window hands back. "Browser can't start here" in a chat whose machine can't run one. |
| Android devices (RES-013, RES-014) | **Done.** The project's switch with its version and shape, Settings' Android card, the device row ("Android 15 · Phone", adb's name, its memory and disk), and the machine's "Android devices at once" (Edit in Settings → Machines, with whether it can run them and why not). Watch on a running device opens its window (Android device · chat): the screen fitted whole, how many watch, "Live · view only", nothing sent to the device; Stop device; the end's reason with Watch again; closing the window ends the stream. |

## Operator

| Feature | Status |
|---|---|
| Operator's page (OPS-001..004) | **Done.** On a server with Operator: a headset in the toolbar (filled while it works, the number of changes waiting as its badge) and View → Operator (⇧⌘O; the Overview moves to ⇧⌘L) put the page in place of the chat. Its header: what the conversation is about (the server or a project; a new one from the menu), the chat it's about, earlier conversations (newest first, a lamp while one works, its waiting count, Delete asked once), a new one. "Operator is off…" or "Operator's model can't be used…" with Open Settings. A new conversation opens on the open project, with the words for it and the four suggestions; it's made on its first message. The transcript comes from Operator's own stream (`/operator/stream`, kept open while connected): its text with no way out of the app (a link to anywhere else is its words and address as text; a picture its alt text), deep links as buttons (Settings' pane, a project's section, a machine, an automation, a chat, a draft that fills the chat's composer), its steps, the change cards (title, target, the change as a red / green diff or a message whole, what it does, the red warning, "Operator: …", Approve / Deny, or how it ended; a 409 shows the card as it is now), the health check (each area with "look into it"), feed posts with when they're due and Undo. The composer queues while it works ("Queued until Operator's turn ends"), Stop ends the turn and keeps what it had written, a refused message comes back to the composer with "Not sent: …". A step's reasoning stored after its text sits above it, not as a row under the answer. |
| Ask Operator about a chat (OPS-004) | **Done.** In the chat's ••• menu and the Chat menu: a new conversation in the chat's project, about that chat. |
| Settings → Operator (OPS-005) | **Done.** On, its model (only ones that passed the tool-call test; a model away from this network says where what it reads goes; one that can't run it says so), the daily token cap with today's use, what it may propose and what stays yours, Clear all (asked once). |
| Elsewhere (OPS-006) | **Done.** A message Operator sent shows "via Operator" under it; its feed posts say "from Operator"; its requests are their own "Operator" row in Usage. |

## Settings

| Feature | Status |
|---|---|
| Models and providers, OpenRouter sign-in, service tier, advisor, memory search | **Done.** An opened advice card stays open when the chat is reopened or its rows rebuilt. |
| Model display names (MODEL-010) | **Done.** A Display name field in a model's prices sheet (only on a server with Operator, as on the desktop); it's the name everywhere a model is named, and an `@` token keeps it whole. |
| Git connections (GitHub App and token, GitLab), repository policy | **Done.** |
| Connected tools (MCP), with OAuth sign-in | **Done.** |
| Web search, Chat, Notifications, Server, Machines, Backups, Usage, Export | **Done.** |

## Mac conventions used instead of the desktop's

- **Shortcuts.** ⌘ replaces Ctrl:
  - ⌘, opens the app's Settings; ⌥⌘, opens Project Settings.
  - ⌘K switches model; ⌘. stops; ⇧⌘. stops with agents.
  - ⌘I opens Needs you; ⇧⌘H the Dashboard; ⇧⌘O Operator; ⇧⌘T Automations; ⇧⌘F the artifacts browser; ⇧⌘L the Overview.
  - ⌥⌘↑ and ⌥⌘↓ go to the previous and next chat; ⌘/ shows Help.
- **Icons.** SF Symbols replace the Lucide icons.
- **Look.** Light and dark mode follow the system. Floating controls use Liquid Glass.
- **Settings.** A standard Settings window with a sidebar.
- **Sheets.** Modal tasks (project settings, automations, artifacts) open as sheets.

## Review

Four independent reviews (network/store, chat, security, settings/dock) found 51 issues. All are fixed.

Not checked on screen yet:
- Device auth's screens (the claim and pair gates, the confirm dialog, the approval panel, Settings → Security, the backups wizard's vault step and the restore's vault key). The flows behind them were run against a live 1.14.0 server through the app's own model.
- In the `@` list of a canvas comment or video note, the note shown when the comment goes to a coordinator. The scratch server has no coordinator artifact.
- A first click with a real pointer on the Changes line numbers while the window is inactive. Only events sent inside the app were used; the pickers and Changes keys were checked the same way.
- The event stream staying up past 10 minutes.
- The CI workflow on a GitHub `macos-26` runner.
