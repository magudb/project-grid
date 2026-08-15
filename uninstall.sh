#!/usr/bin/env bash
# project-grid uninstaller.
#
# Removes the scripts, strips the marked blocks out of your configs, and takes
# the status line and hooks back out of Claude Code. Your own settings survive:
# every edit was inside a marker or an additive hook entry, and if install.sh
# replaced a status line of yours it is put back.
#
#   ./uninstall.sh            remove everything
#   ./uninstall.sh --dry-run  show what would go

set -uo pipefail

PREFIX="${PREFIX:-$HOME/.local/bin}"
CONF_DIR="${XDG_CONFIG_HOME:-$HOME/.config}"
CLAUDE_SETTINGS="$HOME/.claude/settings.json"
SL_STASH="$CONF_DIR/project-grid/prev-statusline.json"
DRY=0
[ "${1:-}" = "--dry-run" ] && DRY=1

OS=$(uname -s)

BEGIN='# >>> project-grid >>>'
END='# <<< project-grid <<<'
CSS_BEGIN='/* >>> project-grid >>> */'
CSS_END='/* <<< project-grid <<< */'

bold=$'\033[1m'; dim=$'\033[90m'; grn=$'\033[32m'; ylw=$'\033[33m'; rst=$'\033[0m'
ok()   { printf '  %s✓%s %s\n' "$grn" "$rst" "$*"; }
warn() { printf '  %s!%s %s\n' "$ylw" "$rst" "$*"; }
step() { printf '\n%s%s%s\n' "$bold" "$*" "$rst"; }
would() { printf '  %swould:%s %s\n' "$dim" "$rst" "$*"; }

# Work out where pane state lives BEFORE deleting the helper that knows. Sweep
# the older /tmp location too, so an upgrade-then-uninstall leaves nothing.
PANE_DIRS=""
if [ -r "$PREFIX/cc-pane-state" ]; then
  # shellcheck source=/dev/null
  . "$PREFIX/cc-pane-state" 2>/dev/null || true
  [ -n "${CC_PANE_DIR:-}" ] && PANE_DIRS="$CC_PANE_DIR"
fi
[ -n "${XDG_RUNTIME_DIR:-}" ] && PANE_DIRS="$PANE_DIRS $XDG_RUNTIME_DIR/cc-panes"
PANE_DIRS="$PANE_DIRS $HOME/.cache/cc-panes /tmp/cc-panes"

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

step "Stopping the menu bar indicator"
MENUBAR_LABEL="com.project-grid.cc-menubar"
PLIST="$HOME/Library/LaunchAgents/${MENUBAR_LABEL}.plist"
if [ -f "$PLIST" ] || pgrep -x cc-menubar >/dev/null 2>&1; then
  if [ "$DRY" = 1 ]; then
    would "unload $MENUBAR_LABEL and remove ${PLIST##*/}"
  else
    # Unload before the binary is deleted, or launchd keeps a dead job around.
    launchctl bootout "gui/$(id -u)/$MENUBAR_LABEL" >/dev/null 2>&1 \
      || launchctl unload -w "$PLIST" >/dev/null 2>&1
    pkill -x cc-menubar >/dev/null 2>&1
    rm -f "$PLIST"
    ok "unloaded and removed ${PLIST##*/}"
  fi
else
  ok "not installed"
fi

step "Removing scripts from $PREFIX"
for n in cc-pane-state cc-statusline cc-hook-state cc-pane-info cc-code \
         cc-workspace cc-goto-waiting cc-goto-pane cc-workspace-status \
         waybar-claude cc-menubar pj; do
  if [ -e "$PREFIX/$n" ]; then
    if [ "$DRY" = 1 ]; then would "rm $PREFIX/$n"; else rm -f "$PREFIX/$n"; ok "$n"; fi
  fi
done

step "Unwiring Claude Code"
if [ -f "$CLAUDE_SETTINGS" ] && jq -e . "$CLAUDE_SETTINGS" >/dev/null 2>&1; then
  # If install.sh took over a status line of yours, it stashed the original.
  # Put that back rather than leaving you with none.
  restore="null"
  if [ -s "$SL_STASH" ] && jq -e . "$SL_STASH" >/dev/null 2>&1; then
    restore=$(cat "$SL_STASH")
  fi

  new=$(jq --argjson restore "$restore" '
    def drop($event):
      if (.hooks[$event]? | type) == "array" then
        .hooks[$event] = ([ .hooks[$event][]
            | .hooks = [ .hooks[]? | select((.command // "") | test("cc-hook-state") | not) ]
            | select((.hooks | length) > 0) ])
        | (if (.hooks[$event] | length) == 0 then .hooks |= del(.[$event]) else . end)
      else . end;
    (if (.statusLine.command // "") | test("cc-statusline")
     then (if $restore == null then del(.statusLine) else .statusLine = $restore end)
     else . end)
    | drop("UserPromptSubmit") | drop("PreToolUse") | drop("Notification")
    | drop("Stop") | drop("SessionEnd")
  ' "$CLAUDE_SETTINGS" 2>/dev/null)

  if [ -n "$new" ] && printf '%s' "$new" | jq -e . >/dev/null 2>&1; then
    if [ "$DRY" = 1 ]; then
      would "remove status line and cc-hook-state entries from $CLAUDE_SETTINGS"
      [ "$restore" != "null" ] && would "restore your previous status line from ${SL_STASH##*/}"
    else
      cp "$CLAUDE_SETTINGS" "$CLAUDE_SETTINGS.bak.$(date +%s)"
      printf '%s\n' "$new" >"$CLAUDE_SETTINGS"
      ok "hooks removed (your other hooks kept)"
      if [ "$restore" != "null" ]; then
        ok "restored the status line you had before installing"
      else
        ok "status line removed"
      fi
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
  would "rm -rf $CONF_DIR/project-grid"
  for d in $PANE_DIRS; do
    [ -d "$d" ] && would "rm -rf $d"
  done
else
  rm -rf "$CONF_DIR/project-grid" 2>/dev/null && ok "removed $CONF_DIR/project-grid"
  for d in $PANE_DIRS; do
    [ -d "$d" ] || continue
    rm -rf "$d" 2>/dev/null && ok "cleared pane state in $d"
  done
fi

printf '\n%sDone.%s Reload tmux (prefix + :source-file …)' "$bold" "$rst"
if [ "$OS" = "Darwin" ]; then
  printf '. The menu bar item is already gone.\n'
else
  printf ' and restart waybar if you used it.\n'
fi
