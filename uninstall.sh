#!/usr/bin/env bash
# project-grid uninstaller.
#
# Removes the scripts, strips the marked blocks out of your configs, and takes
# the status line and hooks back out of Claude Code. Your own settings survive:
# every edit was inside a marker or an additive hook entry.
#
#   ./uninstall.sh            remove everything
#   ./uninstall.sh --dry-run  show what would go

set -uo pipefail

PREFIX="${PREFIX:-$HOME/.local/bin}"
CONF_DIR="${XDG_CONFIG_HOME:-$HOME/.config}"
CLAUDE_SETTINGS="$HOME/.claude/settings.json"
DRY=0
[ "${1:-}" = "--dry-run" ] && DRY=1

BEGIN='# >>> project-grid >>>'
END='# <<< project-grid <<<'
CSS_BEGIN='/* >>> project-grid >>> */'
CSS_END='/* <<< project-grid <<< */'

bold=$'\033[1m'; dim=$'\033[90m'; grn=$'\033[32m'; ylw=$'\033[33m'; rst=$'\033[0m'
ok()   { printf '  %s✓%s %s\n' "$grn" "$rst" "$*"; }
warn() { printf '  %s!%s %s\n' "$ylw" "$rst" "$*"; }
step() { printf '\n%s%s%s\n' "$bold" "$*" "$rst"; }
would() { printf '  %swould:%s %s\n' "$dim" "$rst" "$*"; }

strip_block() { # $1 file, $2 begin, $3 end
  local f="$1" b="$2" e="$3" tmp
  [ -f "$f" ] || return 0
  grep -qF "$b" "$f" || return 0
  if [ "$DRY" = 1 ]; then would "strip project-grid block from $f"; return 0; fi
  cp "$f" "$f.bak.$(date +%s)"
  tmp=$(mktemp)
  awk -v b="$b" -v e="$e" '
    index($0,b) { skip=1; next }
    index($0,e) { skip=0; next }
    !skip { print }
  ' "$f" >"$tmp"
  mv "$tmp" "$f"
  ok "cleaned $f"
}

step "Removing scripts from $PREFIX"
for n in cc-pane-state cc-statusline cc-hook-state cc-pane-info cc-code \
         cc-workspace cc-goto-waiting cc-workspace-status waybar-claude pj; do
  if [ -e "$PREFIX/$n" ]; then
    if [ "$DRY" = 1 ]; then would "rm $PREFIX/$n"; else rm -f "$PREFIX/$n"; ok "$n"; fi
  fi
done

step "Unwiring Claude Code"
if [ -f "$CLAUDE_SETTINGS" ] && jq -e . "$CLAUDE_SETTINGS" >/dev/null 2>&1; then
  new=$(jq '
    def drop($event):
      if (.hooks[$event]? | type) == "array" then
        .hooks[$event] = ([ .hooks[$event][]
            | .hooks = [ .hooks[]? | select((.command // "") | test("cc-hook-state") | not) ]
            | select((.hooks | length) > 0) ])
        | (if (.hooks[$event] | length) == 0 then .hooks |= del(.[$event]) else . end)
      else . end;
    (if (.statusLine.command // "") | test("cc-statusline") then del(.statusLine) else . end)
    | drop("UserPromptSubmit") | drop("PreToolUse") | drop("Notification")
    | drop("Stop") | drop("SessionEnd")
  ' "$CLAUDE_SETTINGS" 2>/dev/null)

  if [ -n "$new" ] && printf '%s' "$new" | jq -e . >/dev/null 2>&1; then
    if [ "$DRY" = 1 ]; then
      would "remove status line and cc-hook-state entries from $CLAUDE_SETTINGS"
    else
      cp "$CLAUDE_SETTINGS" "$CLAUDE_SETTINGS.bak.$(date +%s)"
      printf '%s\n' "$new" >"$CLAUDE_SETTINGS"
      ok "status line and hooks removed (your other hooks kept)"
      warn "if you had a status line before, restore it from a .bak file"
    fi
  else
    warn "could not rewrite $CLAUDE_SETTINGS — edit it by hand"
  fi
fi

step "Cleaning configs"
for f in "$CONF_DIR/tmux/tmux.conf" "$HOME/.tmux.conf" \
         "$CONF_DIR/hypr/bindings.conf" "$CONF_DIR/hypr/hyprland.conf"; do
  strip_block "$f" "$BEGIN" "$END"
done
strip_block "$CONF_DIR/waybar/style.css" "$CSS_BEGIN" "$CSS_END"

if [ -f "$CONF_DIR/waybar/config.jsonc" ] && grep -qF 'custom/claude' "$CONF_DIR/waybar/config.jsonc"; then
  warn "remove the custom/claude module from $CONF_DIR/waybar/config.jsonc by hand"
  warn "(automatic JSONC editing is too easy to get wrong on a config with comments)"
fi

step "Leftovers"
if [ "$DRY" = 1 ]; then
  would "rm -rf $CONF_DIR/project-grid  and  \${XDG_RUNTIME_DIR}/cc-panes"
else
  rm -rf "$CONF_DIR/project-grid" 2>/dev/null && ok "removed $CONF_DIR/project-grid"
  rm -rf "${XDG_RUNTIME_DIR:-/tmp}/cc-panes" 2>/dev/null && ok "cleared pane state"
fi

printf '\n%sDone.%s Reload tmux (prefix + :source-file …) and restart waybar if you used it.\n' "$bold" "$rst"
