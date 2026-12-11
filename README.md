# PortBuddy

A tiny macOS menu bar app that shows which TCP ports your own processes are
listening on — named by the project or app behind each one — and terminates
what you point at. It replaces typing `lsof -i :3000` and then `kill`.

**[中文说明在这里](README.zh-CN.md)**

<p>
  <img src="docs/panel-dark.png" width="360" alt="PortBuddy panel, dark appearance: one row per app, cost column, totals">
  <img src="docs/panel-confirm.png" width="360" alt="Filtered to Google Chrome, with the aggregate's terminate button waiting for its second click">
</p>

<p>
  <img src="docs/settings.png" width="330" alt="Settings: global hot key and launch at login">
</p>

The interface is bilingual: it follows the system language (English or Chinese).

## What you get

- **The culprits are on top.** Rows are ordered by energy used over the last
  hour first, CPU share now as the tie-break, memory after that — so the app
  that has been eating the battery all morning sits above the one that just
  spiked for a second. The ⇅ button in the header orders the list every other
  way — least energy, longest running, newest, most memory, most ports, name,
  port number, each in both directions — and the choice is remembered across
  launches. Ties fall back to the name, so two quiet apps never trade places
  between refreshes.
- **One row per app, not per port.** Every socket your own processes listen on
  is folded into the app behind it — `shop-web`, `api`, `Google Chrome` — with
  a count in front (`▸ 4`). Click the count to open the app into one row per
  port; click it again to fold it back. The name comes from the folder the
  process was started in, else the `.app` bundle it lives in, else the binary
  name. Chrome's per-renderer and GPU helpers carry their own sockets but no
  one thinks of them as separate things, so they land in the same group.
- **A filter for one app at a time.** Click a row's name to narrow the list to
  it — click that name again, or pick **全部 / All** in the header popup, to
  clear it. The popup carries the socket count per app. The filter lives as
  long as the app is running; a fresh launch starts with everything.
- **System daemons are not listed at all.** ControlCenter, rapportd and the rest
  cannot be terminated without root, so they never take up a row.
- **Energy, CPU and memory, per app and in total.** The right of each app row
  is what it cost over the last hour (`0.2 Wh`), what it costs right now
  (`94%` of one core) and what it holds (`1.9 G`) — every process of it added
  up; one socket's row shows its own uptime instead. The line under the list
  adds the visible rows up (energy, CPU, memory, how many apps and ports), so
  "these two apps have used 3.4 Wh and hold 3.6 GB" is a number you can act on.
- **The whole machine and the battery.** The second footer line is what the
  power management controller reports: the machine's own draw right now
  (`machine 47 W`) and the battery — percentage plus what it is taking while
  charging (`battery 24% · charging 3.8 W`), what it is giving while on battery,
  or "plugged in" when it is full. Both come from `PowerTelemetryData` on the
  AppleSmartBattery node and `IOPowerSources`; no root, no `powermetrics`.
- **Terminate (终止)**: the first click arms the capsule and turns it red
  (`确认` / Confirm), the second click sends `SIGTERM`. Hold ⌥ on the second click to
  send `SIGKILL`. Nothing modal, and it falls back to idle by itself after three
  seconds. On an app row the signal goes to **every** process of that app — one
  confirmation for the whole thing, not one per port. Open the group first if
  you want to pick a single socket.
- **Terminate all (全部终止)**: the same two-step, applied to every row on
  screen — so with a filter active, to that app.
- **How long each process has been up** is in the row's tooltip and on the
  opened single-socket rows (`1h2m`, `4m`).
- **A global hot key** (gear icon or right-click → Settings) opens the panel
  from anywhere. The panel deliberately does **not** take keyboard focus: it
  never pulls you out of what you were typing. Settings also carries the
  appearance (System / Light / Dark) and a launch-at-login switch.
- **Click a port number** to copy `http://localhost:<port>`.
- The menu bar badge counts your listening ports.

No sudo, no background daemon, no dependencies, no network access.

## Install

Requires macOS 13 or later and the Xcode Command Line Tools (`xcode-select --install`).

```sh
git clone https://github.com/slow-coding/port-buddy.git
cd port-buddy
make            # universal binary (arm64 + x86_64) into build/PortBuddy.app
make install    # copies it to /Applications and registers it with LaunchServices
```

A prebuilt disk image from the Releases page works the same way: open
`PortBuddy-<version>.dmg` and drag `PortBuddy` into `/Applications` (a
`PortBuddy-<version>.zip` is there too, if you prefer unzipping). The app is
ad-hoc signed, not notarised, so the first launch of a downloaded copy needs
right-click → Open.

To start it at login: System Settings → General → Login Items → add PortBuddy.

## Using it

| Action | Result |
| --- | --- |
| Click the menu bar icon | Opens the panel |
| Hot key from Settings | Same panel, from anywhere in macOS |
| Popup in the header | Filter the list to one app |
| Click a row's name | Same filter, from the row itself; click it again to clear |
| Click the `▸ 4` in front of an app | Open it into one row per port; click again to fold |
| ⇅ in the header | Order the rows: energy (default), uptime, memory, ports, name, port number — both ways |
| **终止 / Terminate** | Arms, second click sends `SIGTERM` to the app / row |
| ⌥ + second click | Sends `SIGKILL` instead |
| **全部终止 / Terminate all** | Arms, second click terminates every row on screen |
| Click a port number | Copies `http://localhost:<port>` |
| Gear icon / right-click → Settings | Appearance, hot key, launch at login |
| Right-click the icon | Refresh, settings, quit |
| ⌘Q while the panel is open | Quits |

The list refreshes every 2 seconds while the panel is open, every 5 seconds
otherwise (the badge keeps counting).

## Command line

```
PortBuddy                        start the menu bar app
PortBuddy --json                 one JSON object per listening socket
PortBuddy --kill 3000            terminate whatever listens on :3000
PortBuddy --kill 3000 --force    send SIGKILL instead of SIGTERM
PortBuddy --kill-group "Google Chrome"   terminate every process of one app
PortBuddy --kill-group "Google Chrome" --dry-run   list them instead
PortBuddy --kill-all --dry-run   list what "terminate all" would hit
PortBuddy --kill-all             terminate every process listed under "Mine"
PortBuddy --version
```

`--json` is one object per line, ready for `jq`, and unlike the panel it also
reports sockets held by system daemons:

```json
{"port":3000,"pid":40042,"name":"website","family":"website","command":"python3.14","argv":"python3 -m http.server 3000","cwd":"/Users/me/demo/website","path":"/opt/homebrew/bin/python3.14","uid":501,"system":false,"started":1795249369,"uptime":280,"memory":104857600,"cpu":12.4,"watts":1.83,"hosts":["127.0.0.1"]}
```

`family` is the grouping key the panel uses (the project folder for a dev
server, the app name otherwise); `memory` is resident bytes; `cpu` and `watts`
are measured over a 0.4s window, because a rate needs two samples. `energy` is
the hour-long figure the panel ranks by — a one-shot run has no history to
subtract, so it prints 0 there and only the app fills it in.

## What it does not do

- **No UDP.** TCP listeners only.
- **No system daemons in the panel.** They are still in `--json`, but they can
  only be signalled with root, so the panel leaves them out.
- **No other users.** Processes outside your account are not listed and cannot
  be signalled; nothing is ever escalated.
- **No background service.** The hot key is Carbon's `RegisterEventHotKey`,
  which needs no Accessibility permission.
- **No history, no logging, no metrics, no network.**

## How it works

- The socket table comes from `lsof -nP -iTCP -sTCP:LISTEN -Fpcun`; the command
  line from `ps -o pid=,command=`; the executable path, working directory,
  start time, resident memory and cumulative CPU time from `proc_pidpath()` /
  `proc_pidinfo(PROC_PIDVNODEPATHINFO / PROC_PIDTBSDINFO / PROC_PIDTASKINFO)`;
  cumulative energy from `proc_pid_rusage(RUSAGE_INFO_V6)`.
- The energy column is "newest minus oldest reading still inside the hour", so
  it starts at zero when the app starts and fills up from there — the tooltip
  says how much of the hour a row actually covers. Machine and battery figures
  come from `PowerTelemetryData` (milliwatts, signed) and `IOPowerSources`.
- CPU share and watts are differences between two scans, not totals: 2% means
  2% of one core since the panel last refreshed. libproc counts CPU time in
  mach absolute time units (24 MHz ticks on Apple silicon), so it is converted
  with `mach_timebase_info` — reading it as nanoseconds makes a core-bound
  process look like it uses 2% of a core.
- Rows are named from the last folder of the working directory (`…/code/shop-web`
  → `shop-web`), else from the app bundle (`…/Google Chrome.app/…` →
  `Google Chrome`, with `… Helper` folded back into its app), else from the
  binary name. Directories that say nothing — home, `/`, temp, and the inside of
  the process's own `.app` — are skipped on purpose, so python servers from two
  projects stay two rows instead of collapsing into `Python`.
- The filter groups rows by that name; the running time comes from the start
  time of the process.
- Termination is `kill(pid, SIGTERM)` or `SIGKILL`, and only ever for processes
  you own that do not live under `/System`, `/usr/libexec`, `/usr/sbin`, `/usr/bin`.
  A row signals each of its distinct pids once.

## Development

```
make bundle   # build build/PortBuddy.app
make run      # build and launch
make icon     # regenerate Resources/AppIcon.icns from Sources/PortGlyph.swift
make check    # JSON sanity check on the scanner
make zip      # build/PortBuddy-<version>.zip for a release
make dmg      # build/PortBuddy-<version>.dmg (app + Applications link)
make clean
```

Layout: `Sources/PortScanner.swift` (socket table → rows), `Sources/PortPanel.swift`
(popover content, filter and the two-step terminate button), `Sources/PortGlyph.swift`
(the mark, in the menu bar and on the app icon), `Sources/AppDelegate.swift`
(status item, refresh, actions), `Sources/CLI.swift`, `Sources/L10n.swift`.

The panel can be driven without a mouse, which is how the terminate button is
tested:

```
# opens the popover, clicks the real terminate button twice, checks the socket is gone
python3 -m http.server 8611 &
./build/PortBuddy.app/Contents/MacOS/PortBuddy --selftest-click 8611

# two sockets of one app, one confirmation, both gone
(cd /tmp/demo-app && python3 -m http.server 8611 &) ; (cd /tmp/demo-app && python3 -m http.server 8612 &)
./build/PortBuddy.app/Contents/MacOS/PortBuddy --selftest-group demo-app

# order the rows through the real menu, then check they came out in that order
./build/PortBuddy.app/Contents/MacOS/PortBuddy --selftest-sort memory-desc
```

The settings window and the hot key are on the same footing:

```
./build/PortBuddy.app/Contents/MacOS/PortBuddy --settings    # opens the modal settings window
./build/PortBuddy.app/Contents/MacOS/PortBuddy --hotkey      # sets ⌥⌘P and prints whether Carbon took it
```

Screenshots come from the same door:

```
./build/PortBuddy.app/Contents/MacOS/PortBuddy --show --debug-frame /tmp/f.txt \
    --appearance dark --filter website --expand website --sort memory-desc --arm 3000
# prints the popover's window id every 5s for 90s into /tmp/f.txt
screencapture -x -l <window-id> panel.png
```

## License

Apache-2.0. See [LICENSE](LICENSE).
