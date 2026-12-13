# Publr Desktop

The desktop app for Publr sites (`../../.agents/specs/publr-desktop.md`). One window, a tab per
open site: the bar and Home are drawn by Desktop itself on the GPU (`platform`'s `ui`), each
tab is the site's admin, signed in, in the system's web view.

```
zig build run         open Desktop
zig build app         zig-out/Publr Desktop.app
zig build app -Doptimize=safe && ditto "zig-out/Publr Desktop.app" "/Applications/Publr Desktop.app"
                      Desktop in Applications, to open like any other app (ReleaseSafe:
                      std.http.Client breaks under ReleaseFast in Zig 0.16)
zig build test        unit tests
packaging/macos/dmg.sh
                      dist/Publr-Desktop-<version>-macos-<cpu>.dmg: built, signed with the Developer ID,
                      notarised, with SHA256SUMS signed by the release key (what updates check)
                      (the version is build.zig.zon's; --local: ad-hoc signed, to check the window)
```

Releases: Actions › Desktop release › Run (`../.github/workflows/desktop-release.yml`), choosing
patch, minor or major. Every platform is built, signed and tested, then tagged
`desktop-v<version>` and released with one signed `SHA256SUMS` over the files, which
Desktop's updates read (`src/update.zig`). Each platform packages itself under `packaging/`.

Keys: Command-T Home, Command-, Settings, Command-W close the tab, Command-1..9 a tab,
Command-R reload, Command-Shift-B the page in your browser. Command-click on a project, an
app, View site or Open admin opens it in your browser instead of a tab.

The sites are the `publr` command's (`../../cli`, linked as the `publr_cli` module): every
listed folder's sites (`~/Publr` and whatever `publr config` or Settings add), grouped by
folder on Home. Desktop starts, stops and removes them, makes new ones and signs into their
admins through the same core; the first run takes over `~/publr-sites` as the command does.
It carries the command beside its executable (`Contents/MacOS/publr`, `zig-out/bin/publr`)
and runs it for sync and deploy (`pull`, `push`, `login --sign-on`, `pack`); `$DESKTOP_PUBLR`
when that is missing, never another `publr` on the PATH. `$PUBLR_CONFIG` points at another config (tests).
`publr://open?folder=<folder>` opens that site's tab (`publr desktop`, `open`, `new`). Settings: the default folder,
other folders, the default account email and the AI tools (Claude Code, Codex, Cursor) with
Publr added to them by `publr setup <tool>` (`src/ai_tools.zig`), also the welcome's last
step. Each start puts the command it carries on
the PATH, as `cli/install.sh` does (`src/command_line.zig`): `~/.local/bin/publr` a link to it,
that folder added to `~/.zshrc` or `~/.bashrc` once; a copy of the command already there is replaced.

The Publr Chrome extension's side-panel terminal runs on Desktop: while it is open, a
WebSocket bridge on `ws://127.0.0.1:7342/pty` gives the extension a login shell on a real
terminal (`src/bridge/`: `server.zig` the sessions and the wire protocol, `websocket.zig`,
`busy.zig` the "agent is working" signal from OSC 133 marks, `pty.zig` the terminal through
libc). Only the extension's pinned id (`chrome-extension://pglbjgoogeeiidalmpnbicncmkplpfad`)
may connect. Shells outlive the side panel for five minutes and end when Desktop quits. The
zsh startup files that add the marks are written to `shell/zdotdir` in Desktop's support
folder. A port already taken (an old `publr-companion`) is said in the log and tried again
every five seconds; `DESKTOP_BRIDGE_PORT` picks another port (tests).

Languages: every word a person sees is marked as Publr marks its own (`translated("…")`,
`translated_count`, `translated_in`; `src/i18n.zig`), and each language is a PO file,
`i18n/<code>.po`, read with Publr's catalogue. `zig run ../../publr/scripts/i18n.zig -- src`
writes the template for translators. Settings › Language: Desktop's own (the Mac's by
default) and the one new projects start in (`publr config language`).

`DESKTOP_SUPPORT_DIR` keeps Desktop's own things in another folder; with `PUBLR_CONFIG`
and `DESKTOP_BRIDGE_PORT` it starts fresh beside the usual Desktop (the welcome included),
signed in to Cloud on its own: the Cloud sign-in is the command's, kept in its `credentials`
beside `config.zon`, one for Desktop and the terminal.
`SELF_TEST=1` prints the window's number for `screencapture -o -l<number>`. The tabs open
at quit are reopened at the next start (`~/Library/Application Support/Publr Desktop`).
