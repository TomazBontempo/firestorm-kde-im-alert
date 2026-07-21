# firestorm-kde-im-alert

Makes KDE Plasma highlight the Firestorm Viewer taskbar icon when a new
individual instant message arrives while Firestorm is running in the
background.

## The problem

On Linux, Firestorm Viewer can request the window manager's attention when
it is *minimized*, but it does not do so reliably when it is simply open
*behind another window*. On Windows, an incoming IM makes the Firestorm
taskbar icon flash. On KDE Plasma, when Firestorm is in the background,
nothing happens: no icon highlight, no taskbar indication, nothing to tell
you a message arrived unless you keep glancing at the window.

This project closes that gap using standard X11/XWayland window management
tools (`wmctrl`, `xprop`) to mark the Firestorm window with the
`demands_attention` state whenever an individual IM is received while
Firestorm doesn't have focus. KDE Plasma then highlights the taskbar icon,
exactly like it does for any other application requesting attention.

## Why not read the unread-message counter in the window title?

An earlier approach watched the Firestorm window title for a counter like
`(1) Firestorm-Releasex64 ...`. It failed in a specific but common case: if
the conversation that received the new message was already the selected
tab, Firestorm considered the message read immediately — even with the
entire window in the background — and the counter never appeared. That
made the whole mechanism unreliable.

This project does not use the title counter, does not require the
"Show number of unread IMs in Firestorm's window title" preference, and
does not re-implement that approach. Instead, it watches for filesystem
events on Firestorm's own transcript logs, which are written every time an
individual IM is received, regardless of which conversation tab is
selected.

## How it works

Firestorm saves a transcript for every conversation while it runs. Each
individual IM has its own `.txt` file inside that avatar's log directory
(for example, a directory like `.../logs/<avatar name>/`, never hardcoded
by this project — you supply it during installation).

The monitor watches that directory with `inotifywait` and reacts to
`close_write` events (a file being finished being written), never to file
*content*:

1. A new write to an individual IM's `.txt` file closes.
2. The monitor locates the Firestorm window with `wmctrl -lx`, matching by
   window class rather than by title or avatar name.
3. It reads the currently active window with `xprop -root _NET_ACTIVE_WINDOW`.
4. Both window ids are normalized (see below) and compared.
5. If Firestorm is not the focused window, it runs:
   `wmctrl -i -r "$firestorm_id" -b add,demands_attention`
6. KDE Plasma highlights the taskbar icon.

By default the monitor ignores:

| File                     | Reason                     |
| ------------------------ | --------------------------- |
| `chat.txt`                | Nearby Chat, not a direct IM |
| `conversation.log`        | Internal metadata, not a transcript |
| `* (group).txt`           | Group conversations         |
| anything not ending `.txt`| Not a transcript file        |

Only individual IM transcripts trigger an alert. The monitor never opens or
reads these files — it only reacts to the filesystem event and inspects the
*filename*.

### Window id normalization

`wmctrl` and `xprop` can report the same window id with a different number
of leading zeros, e.g. `0x0500000a` and `0x500000a` refer to the same
window. The monitor normalizes both sides (stripping the `0x` prefix and
re-formatting as plain hex) before comparing them, so this never causes a
false "unfocused" result.

## Architecture

```
KDE launcher (.desktop, Exec= rewritten by install.sh)
    |
    v
firestorm-with-im-alert (wrapper)
    |-- starts firestorm-im-alert (monitor) in the background
    `-- execs the real Firestorm launcher, forwarding all arguments

New write to an individual IM .txt file
    |
    v
monitor confirms Firestorm is not the focused window
    |
    v
wmctrl adds demands_attention
    |
    v
KDE Plasma highlights the taskbar icon

Firestorm exits
    |
    v
wrapper stops the monitor and exits with Firestorm's exit code
    |
    v
no process is left running
```

The monitor is not a background/login service. It only exists while
Firestorm is open, started and stopped by the wrapper.

**Why blocking on the real Firestorm launcher is safe:** Firestorm's own
`firestorm` launcher script itself runs the real client binary
(`bin/do-not-directly-run-firestorm-bin`) in the foreground and waits for
it to exit before returning. The wrapper here relies on that: it invokes
the configured launcher synchronously and does not return until the
viewer window has actually closed, so its exit code and timing are correct
without needing extra process-tracking logic.

## Compatibility

Validated on:

- Fedora 44, KDE Plasma 6
- Wayland session, Firestorm running under XWayland
- Firestorm 7.2.4.80712
- `wmctrl`, `xprop`, and `inotifywait` all able to see/query the Firestorm
  window and log directory

Because `wmctrl` and `xprop` operate on X11/XWayland windows, this project
depends on Firestorm being visible to those tools. Any current release of
Firestorm running through XWayland should work the same way; this is not
tied to a specific Firestorm version, distribution, or avatar name. If a
future Firestorm release becomes a native Wayland client (no XWayland),
`wmctrl`/`xprop` would no longer see its window and this project would stop
working until a Wayland-native equivalent (e.g. via a compositor's own
protocol) is implemented.

## Requirements

- `bash`
- `wmctrl`
- `xprop`
- `inotifywait` (from `inotify-tools`)

Package names vary by distribution (for example `inotify-tools` on Fedora
and Debian/Ubuntu, sometimes split differently elsewhere). `install.sh`
checks for these commands and tells you exactly which one is missing; it
never installs packages or runs a package manager for you.

## Installation

```sh
./install.sh --firestorm-bin "/path/to/firestorm" --log-dir "/path/to/logs/<avatar>"
```

Optionally, point at a specific `.desktop` launcher to wrap:

```sh
./install.sh --firestorm-bin "/path/to/firestorm" --log-dir "/path/to/logs/<avatar>" \
    --desktop-file "/path/to/firestorm-viewer.desktop"
```

If `--desktop-file` is omitted, install.sh looks for a Firestorm launcher
first in `~/.local/share/applications`, then in the system application
directories (`$XDG_DATA_DIRS`, typically `/usr/share/applications`). If it
finds more than one plausible candidate, it lists them and asks you to pass
`--desktop-file` explicitly rather than guessing. If `--log-dir` is
omitted, it looks for exactly one subdirectory under
`<firestorm-bin-directory>/logs/` that contains transcript files; if there
is more than one (multiple avatars), it lists them and asks for
`--log-dir` explicitly.

What install.sh does:

- Verifies `wmctrl`, `xprop`, and `inotifywait` are present (never installs
  them).
- Validates the Firestorm executable and the log directory.
- Installs the scripts to `~/.local/bin/`.
- Writes the configuration to `~/.config/firestorm-kde-im-alert/config`.
- Copies the resolved `.desktop` launcher into
  `~/.local/share/applications/` (never touches `/usr/share/applications`
  directly) and rewrites only its `Exec=` line to point at the wrapper,
  preserving `Name`, `Icon`, `Categories`, `StartupWMClass`, `Terminal`,
  field codes, and every other field untouched.
- If a launcher already existed at that path in your user directory, it is
  backed up once as `<name>.desktop.before-im-alert` before being
  modified. Re-running install.sh does not create a chain of backups or
  overwrite an existing backup.
- Runs `kbuildsycoca6 --noincremental` if it is available, so Plasma picks
  up the change immediately.
- Prints every file it created or modified.

Installing does **not** touch your currently working Firestorm setup
outside the paths above, does not modify the Firestorm executable, and
never runs with elevated privileges.

## Manual installation

If you prefer not to run `install.sh`:

1. Copy `scripts/firestorm-im-alert`, `scripts/firestorm-with-im-alert`, and
   `scripts/firestorm-kde-im-alert-lib.sh` to `~/.local/bin/` and make the
   first two executable (`chmod +x`).
2. Create `~/.config/firestorm-kde-im-alert/config` with:
   ```
   FIRESTORM_BIN=/path/to/firestorm
   LOG_DIR=/path/to/logs/<avatar>
   ```
3. Copy your Firestorm `.desktop` launcher into
   `~/.local/share/applications/` and change its `Exec=` line to point at
   `~/.local/bin/firestorm-with-im-alert` (keep any trailing field codes,
   e.g. `%f`, unchanged).
4. Run `kbuildsycoca6 --noincremental` (optional, speeds up Plasma picking
   up the change).

## Uninstallation

```sh
./uninstall.sh
```

This stops any running monitor/wrapper process started by this project
(matched by their exact installed path, never a generic "Firestorm"
pattern — the real Firestorm process is never touched), restores any
`.desktop` launcher this project modified from its backup (or removes it
if there was no prior user launcher to restore), removes
`~/.local/bin/firestorm-im-alert`, `firestorm-with-im-alert`, and
`firestorm-kde-im-alert-lib.sh`, and removes
`~/.config/firestorm-kde-im-alert/`. It never removes Firestorm itself,
your logs, or `wmctrl`/`xprop`/`inotify-tools`.

If a launcher was hand-edited after installation (Plasma's own "Edit
Application..." dialog, for instance), `uninstall.sh` detects that the
file no longer matches what was installed and leaves it untouched,
explaining why. Pass `--force` to restore/remove it anyway (this discards
the hand edits). Running `uninstall.sh` more than once is always safe.

## Diagnostics

Confirm `wmctrl` can see the Firestorm window:

```sh
wmctrl -lx | grep -i firestorm
```

Confirm `xprop` can report the active window:

```sh
xprop -root _NET_ACTIVE_WINDOW
```

Manually test the attention state (should highlight the icon immediately):

```sh
wmctrl -r "Firestorm" -b add,demands_attention
```

Manually watch the log directory for the events the monitor reacts to:

```sh
inotifywait -m \
    -e close_write \
    --format '%T %e %f' \
    --timefmt '%H:%M:%S' \
    "/path/to/logs/<avatar>"
```

## Privacy

This project:

- **does not** read the content of any message or transcript;
- **does not** send any data over the network;
- **does not** access credentials of any kind;
- **does not** connect to Second Life or any Firestorm service directly;
- **does not** monitor `conversation.log`;
- only observes filesystem write-completion events and filenames;
- only queries the window title, class, and public window id via `wmctrl`
  and `xprop`;
- only runs commands locally on your machine.

## Limitations

- Depends on Firestorm being visible to X11/XWayland tooling; see
  [Compatibility](#compatibility).
- By default, only individual IMs trigger an alert. Nearby Chat and group
  conversations are intentionally ignored (see the filter table above).
- The monitor identifies the Firestorm window by matching "firestorm" in
  its `WM_CLASS` (via `wmctrl -lx`); a window from an unrelated
  application whose window class happens to contain "firestorm" could in
  principle be matched instead. This has not been observed in practice.
- Automatic detection of the Firestorm executable itself is intentionally
  not implemented; `--firestorm-bin` must always be passed explicitly.
  `--log-dir` and `--desktop-file` can be auto-detected, but installation
  refuses to guess when there is more than one plausible candidate.
- If `uninstall.sh` needs to remove a launcher it created from scratch
  (no prior user launcher existed) and that file was later hand-edited,
  there is no backup to compare against, so it is removed without a
  "hand-edited" warning. This only affects launchers with no pre-existing
  user copy.

## Troubleshooting

- **The icon never highlights.** Confirm `wmctrl -lx | grep -i firestorm`
  actually finds Firestorm's window while it's running. If it doesn't,
  this project cannot see the window either (see Compatibility).
- **The icon highlights even though the message was in a group chat.**
  Check that the filename actually ends in exactly `(group).txt` — some
  custom conversation names could coincidentally look different.
- **Nothing happens when a message arrives.** Confirm the log directory
  in `~/.config/firestorm-kde-im-alert/config` is correct and that
  Firestorm is actually writing transcripts there (see the
  `inotifywait -m` diagnostic above).
- **The Plasma launcher no longer starts Firestorm.** Check
  `~/.local/share/applications/<name>.desktop`'s `Exec=` line; if it was
  corrupted, restore from `<name>.desktop.before-im-alert` if present, or
  re-run `install.sh`.

## Contributing

Issues and pull requests are welcome. Please keep changes shell-only (no
Python, no systemd user services), keep the monitor free of any message
content reading, and run `tests/test-install.sh` (and `shellcheck`, if you
have it installed) before submitting.

## License

MIT License. See [LICENSE](LICENSE).
