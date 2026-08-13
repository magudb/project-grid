#!/usr/bin/env bash
# project-grid installer.
#
# Installs the scripts, points Claude Code's status line and hooks at them, and
# appends a marked block to your tmux config. Desktop integration (waybar,
# Hyprland) is opt-in, because those configs are personal and worth editing
# with your eyes open.
#
#   ./install.sh                    core: scripts + Claude + tmux
#   ./install.sh --waybar --hypr    ...and the desktop bits
#   ./install.sh --dry-run          show what would change, touch nothing
#
# Re-running is safe: every edit is inside a marked block or guarded by a
# check, so a second run updates rather than duplicates.

set -uo pipefail

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
PREFIX="${PREFIX:-$HOME/.local/bin}"
CONF_DIR="${XDG_CONFIG_HOME:-$HOME/.config}"
CLAUDE_SETTINGS="$HOME/.claude/settings.json"
PROJECTS=""
DO_WAYBAR=0 DO_HYPR=0 DRY=0 DO_CLAUDE=1 DO_TMUX=1

BEGIN='# >>> project-grid >>>'
END='# <<< project-grid <<<'
CSS_BEGIN='/* >>> project-grid >>> */'
CSS_END='/* <<< project-grid <<< */'

bold=$'\033[1m'; dim=$'\033[90m'; grn=$'\033[32m'; ylw=$'\033[33m'; red=$'\033[31m'; rst=$'\033[0m'
say()  { printf '%s\n' "$*"; }
ok()   { printf '  %s✓%s %s\n' "$grn" "$rst" "$*"; }
warn() { printf '  %s!%s %s\n' "$ylw" "$rst" "$*"; }
err()  { printf '  %s✗%s %s\n' "$red" "$rst" "$*" >&2; }
step() { printf '\n%s%s%s\n' "$bold" "$*" "$rst"; }
run()  { if [ "$DRY" = 1 ]; then printf '  %swould:%s %s\n' "$dim" "$rst" "$*"; else eval "$@"; fi; }

usage() { sed -n '2,16p' "$0" | sed 's/^# \?//'; exit 0; }

while [ $# -gt 0 ]; do
  case "$1" in
    --waybar)   DO_WAYBAR=1 ;;
    --hypr)     DO_HYPR=1 ;;
    --no-claude) DO_CLAUDE=0 ;;
    --no-tmux)  DO_TMUX=0 ;;
    --dry-run)  DRY=1 ;;
    --prefix)   PREFIX="$2"; shift ;;
    --projects) PROJECTS="$2"; shift ;;
    -h|--help)  usage ;;
    *) err "unknown option: $1"; exit 2 ;;
  esac
  shift
done

[ "$DRY" = 1 ] && say "${dim}dry run — nothing will be written${rst}"

# ----------------------------------------------------------- dependencies
step "Checking dependencies"
missing=0
need() {
  if command -v "$1" >/dev/null 2>&1; then ok "$1"
  else err "$1 — $2"; missing=1; fi
}
optional() {
  if command -v "$1" >/dev/null 2>&1; then ok "$1"
  else warn "$1 not found — $2"; fi
}

need jq   "required: the status line and hooks parse JSON with it"
need git  "required: pane borders show branch and dirty state"
need tmux "required: this is a tmux workspace"
optional fzf     "the pj picker needs it (you can still run: pj <repo> <repo>)"
optional claude  "install Claude Code, or the HUD will have nothing to show"
optional hyprctl "Hyprland only: without it, cc-code always opens a new editor window"

if command -v tmux >/dev/null 2>&1; then
  tv=$(tmux -V | sed 's/[^0-9.]//g')
  tmajor=${tv%%.*}; tminor=${tv#*.}; tminor=${tminor%%.*}; tminor=${tminor%%[!0-9]*}
  if [ "${tmajor:-0}" -lt 3 ] || { [ "${tmajor:-0}" -eq 3 ] && [ "${tminor:-0}" -lt 2 ]; }; then
    err "tmux $tv is too old — 3.2+ needed for pane-border-lines and display-popup"
    missing=1
  else
    ok "tmux $tv"
  fi
fi

case "${BASH_VERSINFO[0]:-0}" in
  [0-3]) err "bash ${BASH_VERSION} is too old — 4.2+ needed"; missing=1 ;;
  *) ok "bash ${BASH_VERSION%%(*}" ;;
esac

[ "$missing" = 1 ] && { err "fix the above and re-run"; exit 1; }

# ----------------------------------------------------------------- scripts
step "Installing scripts to $PREFIX"
run "mkdir -p '$PREFIX'"
for f in "$HERE"/bin/*; do
  name=${f##*/}
  run "cp '$f' '$PREFIX/$name'"
  if [ "$name" = "cc-pane-state" ]; then
    run "chmod 644 '$PREFIX/$name'"      # sourced, never executed
  else
    run "chmod 755 '$PREFIX/$name'"
  fi
  ok "$name"
done

case ":$PATH:" in
  *":$PREFIX:"*) ok "$PREFIX is on your PATH" ;;
  *) warn "$PREFIX is not on your PATH — add: export PATH=\"$PREFIX:\$PATH\"" ;;
esac

# ------------------------------------------------------------ user config
step "Project directory"
if [ -z "$PROJECTS" ]; then
  for guess in "$HOME/Documents/project" "$HOME/projects" "$HOME/code" "$HOME/src" "$HOME/dev"; do
    [ -d "$guess" ] && { PROJECTS="$guess"; break; }
  done
fi
if [ -n "$PROJECTS" ]; then
  count=$(find "$PROJECTS" -maxdepth 2 -name .git -not -path '*/node_modules/*' 2>/dev/null | wc -l)
  ok "$PROJECTS ($count repos)"
  run "mkdir -p '$CONF_DIR/project-grid'"
  if [ "$DRY" = 1 ]; then
    printf '  %swould:%s write %s/project-grid/config\n' "$dim" "$rst" "$CONF_DIR"
  else
    cat >"$CONF_DIR/project-grid/config" <<EOF
# project-grid settings. Environment variables still win over these.

# Where pj looks for git checkouts.
: "\${PJ_ROOT:=$PROJECTS}"

# Name of the tmux session the workspace attaches to.
: "\${CC_WORKSPACE_SESSION:=dev}"
EOF
    ok "wrote $CONF_DIR/project-grid/config"
  fi
else
  warn "no projects directory found — set PJ_ROOT in $CONF_DIR/project-grid/config"
fi

# ------------------------------------------------------------------ claude
if [ "$DO_CLAUDE" = 1 ]; then
  step "Wiring Claude Code"
  hook="$PREFIX/cc-hook-state"
  sl="$PREFIX/cc-statusline"

  if [ ! -f "$CLAUDE_SETTINGS" ]; then
    run "mkdir -p '$HOME/.claude'"
    run "printf '{}\n' > '$CLAUDE_SETTINGS'"
    ok "created $CLAUDE_SETTINGS"
  fi

  if ! jq -e . "$CLAUDE_SETTINGS" >/dev/null 2>&1; then
    err "$CLAUDE_SETTINGS is not valid JSON — fix it first, this would make things worse"
    exit 1
  fi

  backup="$CLAUDE_SETTINGS.bak.$(date +%s)"
  new=$(jq \
    --arg sl "$sl" --arg h "$hook" '
    # true if any hook already registered on this event runs the command
    def has_cmd($event; $cmd):
      ([ (.hooks[$event] // [])[] | (.hooks // [])[] | .command ] | any(. == $cmd));
    def add_hook($event; $matcher; $cmd):
      if has_cmd($event; $cmd) then .
      else .hooks[$event] = ((.hooks[$event] // []) +
        [ (if $matcher == "" then {hooks: [{type:"command", command:$cmd, timeout:5}]}
           else {matcher:$matcher, hooks:[{type:"command", command:$cmd, timeout:5}]} end) ])
      end;
    .statusLine = {type:"command", command:$sl, padding:0, refreshInterval:10}
    | .hooks = (.hooks // {})
    | add_hook("UserPromptSubmit"; "";                          $h + " working")
    | add_hook("PreToolUse";       "";                          $h + " working")
    | add_hook("Notification";     "permission_prompt|idle_prompt"; $h + " waiting")
    | add_hook("Stop";             "";                          $h + " idle")
    | add_hook("SessionEnd";       "";                          $h + " clear")
  ' "$CLAUDE_SETTINGS" 2>/dev/null)

  if [ -z "$new" ] || ! printf '%s' "$new" | jq -e . >/dev/null 2>&1; then
    err "failed to build new settings.json — left untouched"
    exit 1
  fi

  prev_sl=$(jq -r '.statusLine.command // empty' "$CLAUDE_SETTINGS")
  if [ "$DRY" = 1 ]; then
    printf '  %swould:%s back up to %s and set statusLine + 5 hooks\n' "$dim" "$rst" "${backup##*/}"
  else
    cp "$CLAUDE_SETTINGS" "$backup"
    printf '%s\n' "$new" >"$CLAUDE_SETTINGS"
    ok "backed up to ${backup##*/}"
    ok "status line -> cc-statusline"
    ok "hooks -> cc-hook-state (UserPromptSubmit, PreToolUse, Notification, Stop, SessionEnd)"
  fi
  [ -n "$prev_sl" ] && [ "$prev_sl" != "$sl" ] && \
    warn "replaced your status line: $prev_sl"
fi

# ------------------------------------------------------------------- tmux
replace_block() { # $1 target file, $2 content file, $3 begin, $4 end
  local target="$1" content="$2" b="$3" e="$4" tmp
  tmp=$(mktemp)
  if [ -f "$target" ] && grep -qF "$b" "$target"; then
    awk -v b="$b" -v e="$e" -v f="$content" '
      index($0,b) { skip=1; while ((getline line < f) > 0) print line; close(f); next }
      index($0,e) { skip=0; next }
      !skip { print }
    ' "$target" >"$tmp"
  else
    [ -f "$target" ] && cat "$target" >"$tmp"
    printf '\n' >>"$tmp"
    cat "$content" >>"$tmp"
  fi
  mv "$tmp" "$target"
}

if [ "$DO_TMUX" = 1 ]; then
  step "Wiring tmux"
  if [ -f "$CONF_DIR/tmux/tmux.conf" ]; then TMUX_CONF="$CONF_DIR/tmux/tmux.conf"
  elif [ -f "$HOME/.tmux.conf" ];        then TMUX_CONF="$HOME/.tmux.conf"
  else TMUX_CONF="$CONF_DIR/tmux/tmux.conf"; run "mkdir -p '$CONF_DIR/tmux'"; fi

  if [ -f "$TMUX_CONF" ] && grep -qE '^[[:space:]]*set[^#]*status-right' "$TMUX_CONF" \
     && ! grep -qF "$BEGIN" "$TMUX_CONF"; then
    warn "your config already sets status-right; ours will override it"
    warn "to keep yours, delete the status-right line from the installed block"
  fi

  if [ "$DRY" = 1 ]; then
    printf '  %swould:%s add the project-grid block to %s\n' "$dim" "$rst" "$TMUX_CONF"
  else
    [ -f "$TMUX_CONF" ] && cp "$TMUX_CONF" "$TMUX_CONF.bak.$(date +%s)"
    replace_block "$TMUX_CONF" "$HERE/config/tmux.snippet.conf" "$BEGIN" "$END"
    ok "updated $TMUX_CONF"
  fi
fi

# ----------------------------------------------------------------- waybar
if [ "$DO_WAYBAR" = 1 ]; then
  step "Wiring waybar"
  WB="$CONF_DIR/waybar/config.jsonc"
  WC="$CONF_DIR/waybar/style.css"
  if [ ! -f "$WB" ]; then
    err "$WB not found — skipping"
  else
    if grep -qF 'custom/claude' "$WB"; then
      ok "module already present"
    elif [ "$DRY" = 1 ]; then
      printf '  %swould:%s add custom/claude to %s\n' "$dim" "$rst" "$WB"
    else
      cp "$WB" "$WB.bak.$(date +%s)"
      # add to modules-right, then define the module before the final brace
      tmp=$(mktemp)
      awk '
        !added && /"modules-right"[[:space:]]*:[[:space:]]*\[/ { print; print "    \"custom/claude\","; added=1; next }
        { print }
      ' "$WB" >"$tmp"
      awk '
        # first file: the module body, minus comments and blank lines
        NR==FNR {
          if ($0 !~ /^[[:space:]]*\/\// && $0 !~ /^[[:space:]]*$/) mod[++n]=$0
          next
        }
        { lines[++last]=$0 }
        END {
          # the final "}" of the document, and the entry just before it
          close_i = last
          while (close_i > 1 && lines[close_i] ~ /^[[:space:]]*$/) close_i--
          prev = close_i - 1
          while (prev > 1 && lines[prev] ~ /^[[:space:]]*$/) prev--
          for (i = 1; i <= last; i++) {
            if (i == prev && lines[i] !~ /,[[:space:]]*$/) {
              sub(/[[:space:]]+$/, "", lines[i]); print lines[i] ","
            } else if (i == close_i) {
              for (j = 1; j <= n; j++) print "  " mod[j]
              print lines[i]
            } else print lines[i]
          }
        }
      ' "$HERE/config/waybar.module.jsonc" "$tmp" >"$WB"
      rm -f "$tmp"
      if sed 's://.*$::' "$WB" | jq -e . >/dev/null 2>&1; then
        ok "added custom/claude to $WB"
        # defined but not placed on the bar is a silent no-show; say so
        if ! sed 's://.*$::' "$WB" | jq -e '
              [ (.["modules-left"]//[]), (.["modules-center"]//[]), (.["modules-right"]//[]) ]
              | flatten | index("custom/claude")' >/dev/null 2>&1; then
          warn "no modules-* list to add it to — put \"custom/claude\" in one yourself"
        fi
      else
        err "edit produced invalid JSON — restoring backup"
        cp "$(ls -t "$WB".bak.* | head -1)" "$WB"
        warn "add the module by hand from config/waybar.module.jsonc"
      fi
    fi

    if [ -f "$WC" ] && grep -qF "$CSS_BEGIN" "$WC"; then
      ok "styles already present"
    elif [ "$DRY" = 1 ]; then
      printf '  %swould:%s append styles to %s\n' "$dim" "$rst" "$WC"
    else
      [ -f "$WC" ] && cp "$WC" "$WC.bak.$(date +%s)"
      printf '\n' >>"$WC"
      cat "$HERE/config/waybar.style.css" >>"$WC"
      ok "appended styles to $WC"
    fi
    warn "restart waybar from an interactive terminal: omarchy restart waybar"
  fi
fi

# --------------------------------------------------------------- hyprland
if [ "$DO_HYPR" = 1 ]; then
  step "Wiring Hyprland"
  HB="$CONF_DIR/hypr/bindings.conf"
  [ -f "$HB" ] || HB="$CONF_DIR/hypr/hyprland.conf"
  if [ ! -f "$HB" ]; then
    err "no Hyprland config found — skipping"
  elif grep -qF 'cc-workspace' "$HB"; then
    ok "binding already present"
  elif grep -rqiE '^[[:space:]]*bind[a-z]*[[:space:]]*=[[:space:]]*SUPER[[:space:]]+SHIFT[[:space:]]*,[[:space:]]*P[[:space:]]*,' "$CONF_DIR/hypr/" 2>/dev/null; then
    err "SUPER+SHIFT+P is already bound — add the binding by hand on a free key"
  elif [ "$DRY" = 1 ]; then
    printf '  %swould:%s add SUPER+SHIFT+P to %s\n' "$dim" "$rst" "$HB"
  else
    cp "$HB" "$HB.bak.$(date +%s)"
    printf '\n%s\nbindd = SUPER SHIFT, P, Project workspace, exec, %s/cc-workspace\n%s\n' \
      "$BEGIN" "$PREFIX" "$END" >>"$HB"
    ok "added SUPER+SHIFT+P to $HB"
    command -v hyprctl >/dev/null && { hyprctl reload >/dev/null 2>&1 && ok "hyprctl reload"; }
  fi
fi

# ------------------------------------------------------------------- done
step "Done"
say "  Reload tmux config:   tmux source-file \"\${TMUX_CONF:-~/.config/tmux/tmux.conf}\""
say "  Then start a ${bold}new${rst} Claude session — hooks and the status line load at startup."
say ""
say "  ${bold}pj${rst}                 pick projects, open them side by side"
say "  ${bold}prefix + Space${rst}     jump to whichever pane is waiting on you"
say "  ${bold}prefix + o${rst}         open this pane's repo in your editor"
[ "$DO_WAYBAR" = 0 ] && say "  ${dim}desktop bar not installed — re-run with --waybar${rst}"
[ "$DO_HYPR" = 0 ]   && say "  ${dim}Hyprland binding not installed — re-run with --hypr${rst}"
