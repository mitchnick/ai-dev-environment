# Antigravity CLI (`agy`)

## Configuration

- `config/settings.json` — sanitized CLI preferences, permissions, status line, and terminal title; trusted workspaces and MCP servers are excluded
- `config/hooks.json` — registers the two hooks below; merge it into `~/.gemini/config/hooks.json`
- `config/AGENTS.md` — symlink to the shared global instructions (`claude-code/config/CLAUDE.md`), installed at `~/.gemini/AGENTS.md`
- `config/aliases.sh` — `ag` alias (`agy --dangerously-skip-permissions`)

## Why built-in `search_web` is kept enabled

In Claude Code, `WebSearch` is denied so searches go through `keenable`. On Antigravity, built-in `search_web` is intentionally kept enabled because on Google's models it invokes Google Search directly and gives strong native results. `keenable` remains allowed via CLI and MCP for server-side page extraction (`keenable fetch`) and deeper `--mode pro` searches.

## Custom scripts

- `custom/statusline/statusline.sh` — Nerd Font v3 p10k-lean status line matching Claude Code's layout (`✦ · folder · branch · ctx% · model · effort [· mode]`) with a sky-blue Antigravity mark
- `custom/statusline/title.sh` — plain-text terminal window title (`spinner · thread-title · project`) mirroring Codex's `terminal_title`

## Hooks

Both are Python 3.9+ scripts installed in `~/.gemini/config/hooks/`. Like every user hook in agy, they fail open on errors.

- `custom/hooks/envrc-guard` (`PreToolUse`) — blocks any tool or shell command that reads or touches `.envrc`, plus `direnv export/exec/show/dump/status`, matching Claude Code's deny list. `settings.json` only stops `read_file(.envrc)`: command rules match by prefix, so `cat .envrc` and `grep X .envrc` otherwise run, even under `ag`. `direnv allow`, `deny` and `reload` still work.
- `custom/hooks/claude-md-bridge` (`SessionStart`) — agy reads `AGENTS.md` and `GEMINI.md` but never `CLAUDE.md`. Once per new conversation, this hook passes in the project's `CLAUDE.md`, `.claude/CLAUDE.md` and `CLAUDE.local.md` from the repo root down to the working directory, and unscoped `.claude/rules/*.md`. It also lists path-scoped rules and nested `CLAUDE.md` files for agy to read when they apply. Files agy already loads as `AGENTS.md`, and the global `~/.claude/CLAUDE.md`, are skipped.

## Excluded (machine-local only)

- `~/.gemini/config/mcp_config.json` (MCP servers and API headers)
- Other hooks in `~/.gemini/config/hooks.json` (the Herdr autoname adapter, session archiving, Gaffer's own hook)
- `~/.gemini/config/skills.json` (local skill path mapping)
- `trustedWorkspaces` and personal project paths in `settings.json`
