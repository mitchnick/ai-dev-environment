# Rex

[Rex](https://www.superlogical.com/rex/docs) with the Herdr app's customizations ported to it: Herdr's keys, plus the mods worth keeping, rebuilt as Rex custom actions. Install it with [SETUP.md Appendix R](../SETUP.md#appendix-r-rex). The keys are in [SHORTCUTS.md](../SHORTCUTS.md#rex--sessions).

A Herdr **space** is a Rex **session**, a tab is a tab (a "window" in Rex's CLI and API), and a pane is a **block**. Rex's only custom UI is the command palette (`rex.ui.pick` and `rex.ui.input` in an action), so:

- Herdr's panels came back as palette flows (servers, usage) or floating panes (git).
- Herdr's restyled chrome has no counterpart: `tabs-plus`, `pane-plus`, `agents-plus`, `workspace-chrome-plus`, the slow spinners and the horn icon.

## Inventory

`config/` mirrors `~/.config/rex/`:

| Path | What |
|---|---|
| `config/init.lua` | Every key binding. It loads each `modules/<name>.lua` with a pcall-guarded `require`, and binds a module's keys only once it loads, so a missing or broken module leaves the rest working |
| `config/modules/status.lua` | `apply_alert_settings` ("Apply Herdr-style Alerts", palette only): blocked gets a tab indicator, a notification and a sound; done, working and error get a tab indicator only. These are herdr-attention's rules |
| `config/modules/agents.lua` | `effort_cycle` runs `rex-cycle-effort` detached. `agent_next`/`agent_previous` focus panes running claude, codex or pi, across sessions in sidebar order, and wrap. A resume rule lets restored sessions reopen Pi chats (`pi --session <uuid>`) |
| `config/modules/palette.lua` | `model_picker` (types Esc e). `link_picker` and `link_copy`, which read from `rex-links`. `pane_move_menu`: re-split, swap, move to another tab, a new tab, another session or a new one, or move the whole tab to a session. `session_goto {index}` |
| `config/modules/layout.lua` | `arrange_wide`/`arrange_laptop` arrange a tab into 4 or 2 equal columns, moving blocks within the tab so every process survives. `git_graph`/`git_changes` open a floating `rex-git-view`, and the same key closes it |
| `config/modules/servers.lua` | `servers`: the Herdr app's Servers panel as a palette flow on top of `herdr-app-servers` |
| `config/modules/usage.lua` | `usage`: the sidebar Usage block as a palette list, from `rex-usage --json` |

`bin/` installs into `~/.local/bin/`:

| Script | What |
|---|---|
| `rex-cycle-effort` | Routes Cmd+Shift+E by the block's foreground program. Claude goes to `claude-cycle-effort-rex`. Codex gets `alt+shift+e` for a managed shortcuts build, else `alt+.`. Pi gets `alt+shift+e`. Port of `herdr-app-cycle-effort` |
| `claude-cycle-effort-rex` | Steps Claude Code's model picker one effort level with `rex send-key` and `rex capture`, zooming a short pane while it works. Port of `claude-cycle-effort-hc` |
| `rex-links` | The URLs an agent mentioned, newest first, as JSON. It reads the Claude or Codex transcript, else the screen and scrollback. Port of `herdr-app-links`, which came from openr (MIT) |
| `rex-grid` | `quad` or `dual`: a new 2x2 or side-by-side tab in the caller's session and folder. Exits 3 outside Rex, so `ghostty-quad`/`ghostty-dual` fall back |
| `rex-git-view` | `graph` or `changes`, for the git floats. Uses lazygit, tig or gitui when installed; otherwise shows `git log --graph`, or status plus diff, in `less` |
| `rex-usage` | The usage table: `--watch` redraws it in a floating pane, `--json` feeds the palette. It only reads `herdr-usage`'s files |

Every script uses `$HOME`/`Path.home()` and runs on macOS's own Python 3.9: Rex runs actions with `PATH=/usr/bin:/bin:/usr/sbin:/sbin`. The scripts look for `rex` in `$REX_BIN`, then `PATH`, then the app's `Versions/Current` bundle.

These Herdr app files changed for Rex and still work in Herdr:

| Path | Change |
|---|---|
| `herdr-app/bin/herdr-app-autoname` | With `REX_BLOCK` set, it names Rex panes (block label) and tabs (window label). Claude's SessionEnd hook, and Pi on quit, give the pane its old label back |
| `herdr-app/bin/herdr-app-servers` | `status --cached` keeps each server's last health answer, so the palette opens in well under a second |
| `pi/extensions/custom/herdr-app-autoname.ts` | Runs in Rex as well as Herdr, and sends SessionEnd when Pi quits |
| `ghostty/helpers/ghostty-quad`, `ghostty-dual` | Try `rex-grid` first, then `herdr-app-grid`, then a Ghostty window |
| `~/.zshenv` ([SETUP section 4](../SETUP.md#claude-preferences-and-runtime-files)) | Leaves Claude's terminal titles on in Rex, which also keeps its status reports on |

## Agent status

Claude Code, Codex and Pi report their own state with the [Program Status Protocol](https://www.superlogical.com/rex/docs/build/program-status), which reaches Rex as `app=claude-code`, `codex` and `pi`. Rex shows it as:
- tab spinners;
- the activity view (Cmd+.);
- dots in the session picker;
- the alerts `apply_alert_settings` sets.

No hooks are needed. This replaces the legacy herdr-attention plugin and its Claude detection override.

Claude reports only while `CLAUDE_CODE_DISABLE_TERMINAL_TITLE` is unset, and the same switch turns off its terminal titles. `~/.zshenv` keeps titles off in Ghostty but leaves both on in Rex terminals (`REX_BLOCK` set). A Claude session started before that change shows no status until it is restarted.

## Keys

The keys are Herdr's; [SHORTCUTS.md](../SHORTCUTS.md#rex--sessions) lists them all. These Rex defaults keep their keys: Cmd+K (session picker), Cmd+Shift+P (command palette, where every custom action also appears) and Cmd+F (find).

These Rex defaults give up their keys:

| Key | Rex default | Now |
|---|---|---|
| Cmd+Alt+Left/Right | Focus pane left/right | Previous/next tab |
| Cmd+Alt+Up/Down | Focus pane up/down | Previous/next session |
| Cmd+Alt+[ / ] | Navigate back/forward | Previous/next session |
| Cmd+Shift+Arrows | Split in that direction | Move the pane that way (swap) |
| Cmd+Alt+Shift+Left/Right | Move pane left/right | Move tab |
| Cmd+Alt+Shift+Up/Down | Move pane up/down | Previous/next agent |
| Cmd+Shift+T | Undo close | Rename tab |
| Cmd+Shift+N | New window | Rename pane |
| Cmd+Shift+W | Close window | Close session |
| Cmd+G | Find next | Go to Anything |
| Cmd+Shift+G | Go to directory, find previous | Git graph |
| Cmd+M | macOS Minimize | Move pane to another tab |

## How it differs from Herdr

- **Panels are snapshots.** The servers and usage lists show the state when they open and don't update while open. Without lazygit, tig or gitui, the git floats show `less`: q closes them, and pressing the key twice refreshes.
- **No toasts.** Rex has no notification action. A refused action fails with its reason, and a server start that fails later shows in its row and at the top of the next list.
- **Notifications only in the background.** Rex sends system notifications only while it is in the background. Herdr also alerted on the focused pane.
- **This machine only.** The servers list covers this machine, not other hosts. Session numbers and agent navigation cover this server's sessions.
- **Codex keeps its pane name after quitting.** Codex can't say which pane a chat ended in, so it sends no SessionEnd.
- **Links are copied on the server's machine.** `link_copy` uses `pbcopy` there, while `link_picker` always opens links on the Mac running the app.
- **Swap needs a neighbour.** The move menu offers only directions that have a pane on that side.
- **Fixed in the port.** Herdr's router compared four fingerprint fields of the managed Codex build against records that now hold three. So Herdr never recognised the build and always sent `alt+.`. `rex-cycle-effort` compares the last three fields; `herdr-app-cycle-effort` still has the bug.

## Tests

```sh
python3 -B -m unittest discover -s rex/tests -p 'test_*.py'
/usr/bin/python3 -B -m unittest discover -s rex/tests -p 'test_*.py'   # the Python 3.9 actions run on
cd rex/tests
S="$(rex new rextest-check --json | jq -r .session_id)"
for f in test_layout.lua test_agents.lua test_live.lua test_servers_live.lua; do rex do -s "$S" "$f"; done
rex kill "$S"
```

`test_live.lua` and `test_servers_live.lua` refuse to run outside a session whose label starts with `rextest`, and clean up after themselves. The servers suite uses a temporary server list and never touches a real dev server. `order_cases.lua` is data for the layout tests.

In Rex's Lua, a local written through an upvalue can be lost after `pcall` has caught an error. Table fields are unaffected, so the suites count results in tables.

## Updating this export

Copy from a working machine, never the other way round, then review the diff:

```sh
cp -p "$HOME/.config/rex/init.lua" rex/config/
cp -p "$HOME/.config/rex/modules/"*.lua rex/config/modules/
for s in rex/bin/*; do cp -p "$HOME/.local/bin/$(basename "$s")" rex/bin/; done
git diff --stat -- rex
```

Add new modules and scripts by name. Before committing, search the diff for home paths, account names, machine names and project names.
