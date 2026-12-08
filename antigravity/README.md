# Antigravity CLI (`agy`)

## Configuration

- `config/settings.json` — sanitized CLI preferences, permissions, status line, and terminal title; trusted workspaces, hooks, and MCP servers are excluded
- `config/AGENTS.md` — symlink to the shared global instructions (`claude-code/config/CLAUDE.md`), installed at `~/.gemini/AGENTS.md`
- `config/aliases.sh` — `gm` alias (`agy --dangerously-skip-permissions`; overrides Oh My Zsh's `gm='git merge'`)

## Why built-in `search_web` is kept enabled

In Claude Code, `WebSearch` is denied so searches go through `keenable`. On Antigravity, built-in `search_web` is intentionally kept enabled because on Google's models it invokes Google Search directly and gives strong native results. `keenable` remains allowed via CLI and MCP for server-side page extraction (`keenable fetch`) and deeper `--mode pro` searches.

## Custom scripts

- `custom/statusline/statusline.sh` — Nerd Font v3 p10k-lean status line matching Claude Code's layout (`✦ · folder · branch · ctx% · model · effort [· mode]`) with a sky-blue Antigravity mark
- `custom/statusline/title.sh` — plain-text terminal window title (`spinner · thread-title · project`) mirroring Codex's `terminal_title`

## Excluded (machine-local only)

- `~/.gemini/config/mcp_config.json` (MCP servers and API headers)
- `~/.gemini/config/hooks.json` and `~/.gemini/config/hooks/` (local safety guards, project `CLAUDE.md` bridge, autoname/archive hooks)
- `~/.gemini/config/skills.json` (local skill path mapping)
- `trustedWorkspaces` and personal project paths in `settings.json`
