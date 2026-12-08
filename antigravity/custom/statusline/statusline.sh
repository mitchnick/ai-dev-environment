#!/bin/bash
# ~/.gemini/antigravity-cli/statusline.sh
# Mirrors ~/.claude/statusline-command.sh (p10k lean style):
#   mark · dir · git-branch · ctx% · model · effort [· mode]

input=$(cat)

# --- Product mark + Nerd Font v3 icons (UTF-8 via octal printf) ---
icon_agy=$(printf    '\342\234\246')       # U+2726  four-pointed star (Gemini/Antigravity)
icon_folder=$(printf '\357\204\224')       # U+F114  folder (outline)
icon_git=$(printf    '\356\234\245')       # U+E725  git branch
icon_model=$(printf  '\363\260\231\264')   # U+F0674 nf-md-creation (sparkles)
icon_ctx=$(printf    '\342\227\213')       # U+25CB  white circle
icon_effort=$(printf '\363\260\223\205')   # U+F04C5 nf-md-gauge (speedometer)

# --- ANSI colors (256-color, matching Claude statusline palette) ---
RESET=$'\033[0m'
DIM=$'\033[2m'
BOLD=$'\033[1m'
SKY=$'\033[38;5;75m'       # Antigravity mark (distinct from Claude peach)
BLUE=$'\033[38;5;39m'      # folder label
GREEN=$'\033[38;5;106m'    # traffic-light low
PEACH=$'\033[38;5;173m'    # git clean
YELLOW=$'\033[38;5;214m'   # warning / dirty / high effort
RED=$'\033[38;5;197m'      # high usage / max effort
ORANGE=$'\033[38;5;208m'   # xhigh effort
MAGENTA=$'\033[38;5;135m'  # model
CYAN=$'\033[38;5;45m'      # medium effort / plan mode
GRAY=$'\033[38;5;245m'     # separator

color_pct() {
  local n=$1
  if [ "$n" -ge 80 ]; then echo "$RED"
  elif [ "$n" -ge 50 ]; then echo "$YELLOW"
  else echo "$GREEN"
  fi
}

color_effort() {
  case "$1" in
    low)    echo "$GREEN" ;;
    medium) echo "$CYAN" ;;
    high)   echo "$YELLOW" ;;
    xhigh)  echo "$ORANGE" ;;
    max)    echo "$RED" ;;
    *)      echo "$GRAY" ;;
  esac
}

sep="${GRAY} · ${RESET}"

# --- 1. Directory ---
current_dir=$(printf '%s' "$input" | jq -r '.workspace.current_dir // .workspace.project_dir // .cwd // ""')
if [ -n "$current_dir" ]; then
  folder_name=$(basename "$current_dir")
else
  folder_name="~"
fi
dir_seg="${SKY}${icon_agy}${RESET}${sep}${BLUE}${icon_folder} ${BOLD}${folder_name}${RESET}"

# --- 2. Git branch (skip optional locks to avoid contention) ---
git_seg=""
if [ -n "$current_dir" ]; then
  branch=$(git -C "$current_dir" --no-optional-locks branch --show-current 2>/dev/null)
  if [ -n "$branch" ]; then
    dirty=$(git -C "$current_dir" --no-optional-locks status --porcelain 2>/dev/null | head -1)
    if [ -n "$dirty" ]; then
      git_seg="${sep}${YELLOW}${icon_git} ${branch} *${RESET}"
    else
      git_seg="${sep}${PEACH}${icon_git} ${branch}${RESET}"
    fi
  fi
fi

# --- 3. Context window usage ---
ctx_seg=""
used=$(printf '%s' "$input" | jq -r '.context_window.used_percentage // empty')
if [ -n "$used" ]; then
  used_int=$(printf '%.0f' "$used")
  ctx_color=$(color_pct "$used_int")
  ctx_seg="${sep}${ctx_color}${icon_ctx} ${used_int}%${DIM} ctx${RESET}"
fi

# --- 4. Model + Effort ---
model=$(printf '%s' "$input" | jq -r '.model.display_name // ""')
effort=$(printf '%s' "$input" | jq -r '.model.effort // empty')

# Antigravity display_name often embeds "(High)" / "(XHigh)" at the end.
# Strip the parenthetical suffix when effort is rendered separately so it doesn't repeat.
if [ -n "$model" ] && [ -n "$effort" ]; then
  model=$(printf '%s' "$model" | sed -E 's/[[:space:]]*\((Low|Medium|High|XHigh|Max)\)$//')
fi

model_seg=""
[ -n "$model" ] && model_seg="${sep}${MAGENTA}${icon_model} ${model}${RESET}"

effort_seg=""
if [ -n "$effort" ]; then
  effort_color=$(color_effort "$effort")
  effort_seg="${sep}${effort_color}${icon_effort} ${effort}${RESET}"
fi

# --- 5. Non-default cycle mode indicator (plan / accept-edits) ---
mode_seg=""
cycle_mode=$(printf '%s' "$input" | jq -r '.cycle_mode // empty')
case "$cycle_mode" in
  plan)         mode_seg="${sep}${CYAN}plan${RESET}" ;;
  accept-edits) mode_seg="${sep}${YELLOW}accept-edits${RESET}" ;;
esac

printf "%s%s%s%s%s%s" "$dir_seg" "$git_seg" "$ctx_seg" "$model_seg" "$effort_seg" "$mode_seg"
