#!/bin/bash
# ~/.gemini/antigravity-cli/title.sh
# Mirrors Codex terminal_title = ["spinner", "thread-title", "project"]
# Prints a single line of plain text (no ANSI escape sequences).

input=$(cat)

state=$(printf '%s' "$input" | jq -r '.agent_state // "idle"')
title=$(printf '%s' "$input" | jq -r '.conversation_title // empty')
cwd=$(printf '%s' "$input" | jq -r '.workspace.current_dir // .workspace.project_dir // .cwd // ""')
project=$([ -n "$cwd" ] && basename "$cwd" || echo "agy")

case "$state" in
  working|tool_use|initializing) prefix="⠋" ;;
  reviewing)                     prefix="?" ;;
  error)                         prefix="!" ;;
  *)                             prefix="✦" ;;
esac

if [ -n "$title" ]; then
  printf '%s %s · %s\n' "$prefix" "$title" "$project"
else
  printf '%s %s\n' "$prefix" "$project"
fi
