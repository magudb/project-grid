#!/usr/bin/env bash
# project-grid installer.
#
# Installs the scripts, points Claude Code's status line and hooks at them, and
# appends a marked block to your tmux config. Desktop integration is opt-in,
# because those configs are personal and worth editing with your eyes open.
#
#   ./install.sh                     core: scripts + Claude + tmux
#   ./install.sh --menubar           ...and the macOS menu-bar indicator
#   ./install.sh --waybar --hypr     ...and the Linux desktop bits
#   ./install.sh --dry-run           show what would change, touch nothing
#
#   --keep-statusline     leave Claude Code's existing status line alone
#   --replace-statusline  replace it without asking (for unattended installs)
#   --projects <dir>      where your git checkouts live
#   --prefix <dir>        where to put the scripts (default ~/.local/bin)
#
# Re-running is safe: every edit is inside a marked block or guarded by a
# check, so a second run updates rather than duplicates.

set -uo pipefail

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
PREFIX="${PREFIX:-$HOME/.local/bin}"
CONF_DIR="${XDG_CONFIG_HOME:-$HOME/.config}"
CLAUDE_SETTINGS="$HOME/.claude/settings.json"
PROJECTS=""
DO_WAYBAR=0 DO_HYPR=0 DO_MENUBAR=0 DRY=0 DO_CLAUDE=1 DO_TMUX=1
MENUBAR_LABEL="com.project-grid.cc-menubar"
KEEP_SL=0 REPLACE_SL=0
TMUX_CONF=""

OS=$(uname -s)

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

# Print the header comment block, however long it happens to be. A hardcoded
# line range drifts every time the header is edited, and `sed 's/^# \?//'`
# leaves the prefixes on BSD sed, where `\?` is a literal question mark.
usage() {
  awk 'NR>1 { if ($0 !~ /^#/) exit; sub(/^#[[:space:]]?/, ""); print }' "$0"
  exit 0
}

while [ $# -gt 0 ]; do
  case "$1" in
    --waybar)     DO_WAYBAR=1 ;;
    --hypr)       DO_HYPR=1 ;;
    --menubar)    DO_MENUBAR=1 ;;
    --no-claude)  DO_CLAUDE=0 ;;
    --no-tmux)    DO_TMUX=0 ;;
    --keep-statusline)    KEEP_SL=1 ;;
    --replace-statusline) REPLACE_SL=1 ;;
    --dry-run)    DRY=1 ;;
    --prefix)     PREFIX="$2"; shift ;;
    --projects)   PROJECTS="$2"; shift ;;
    -h|--help)    usage ;;
    *) err "unknown option: $1"; exit 2 ;;
  esac
  shift
done

[ "$DRY" = 1 ] && say "${dim}dry run — nothing will be written${rst}"

# Refuse the other platform's desktop flags rather than letting them fall
# through to a confusing "config not found".
case "$OS" in
  Darwin)
    [ "$DO_WAYBAR" = 1 ] && { err "--waybar is Linux only; use --menubar on macOS"; exit 2; }
    [ "$DO_HYPR" = 1 ]   && { err "--hypr is Linux only (Hyprland does not run on macOS)"; exit 2; }
    ;;
  *)
    [ "$DO_MENUBAR" = 1 ] && { err "--menubar is macOS only; use --waybar on Linux"; exit 2; }
    ;;
esac

# ----------------------------------------------------------- dependencies
step "Checking dependencies"
missing=0
brew_want=""
need() {
  if command -v "$1" >/dev/null 2>&1; then ok "$1"
  else err "$1 — $2"; missing=1; brew_want="$brew_want $1"; fi
}
optional() {
  if command -v "$1" >/dev/null 2>&1; then ok "$1"
  else warn "$1 not found — $2"; fi
}

need jq   "required: the status line and hooks parse JSON with it"
need git  "required: pane borders show branch and dirty state"
need tmux "required: this is a tmux workspace"

# GNU timeout. Undeclared until now, and its absence is invisible: every
# time-boxed call fails as a unit, so the git segment silently disappears from
# the border AND the "● NEEDS YOU" badge silently degrades to "● YOUR TURN"
# forever. Homebrew coreutils ships it as both names.
if command -v timeout >/dev/null 2>&1 || command -v gtimeout >/dev/null 2>&1; then
  ok "timeout"
else
  err "timeout — required: the HUD time-boxes its git and stdin reads with it"
  missing=1
  [ "$OS" = "Darwin" ] && brew_want="$brew_want coreutils"
fi

optional fzf    "the pj picker needs it (you can still run: pj <repo> <repo>)"
optional claude "install Claude Code, or the HUD will have nothing to show"

case "$OS" in
  Darwin)
    if [ -d "/Applications/Visual Studio Code.app" ] \
       || [ -d "$HOME/Applications/Visual Studio Code.app" ] \
       || command -v code >/dev/null 2>&1; then
      ok "Visual Studio Code"
    else
      warn "VS Code not found — prefix+o and border double-click will do nothing"
    fi
    # The menu bar indicator is a small Swift binary compiled at install time.
    # swiftc ships with the Command Line Tools, so there is nothing to install
    # beyond what a Mac with git already has.
    if [ "$DO_MENUBAR" = 1 ]; then
      if command -v swiftc >/dev/null 2>&1; then
        ok "swiftc ($(swiftc --version 2>/dev/null | head -1 | sed 's/ (.*//'))"
      else
        err "swiftc — required by --menubar; install with: xcode-select --install"
        missing=1
      fi
    fi
    ;;
  Linux)
    optional hyprctl "Hyprland only: without it, cc-code always opens a new editor window"
    ;;
esac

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
  [0-3]) err "bash ${BASH_VERSION} is too old — 4.2+ needed"; missing=1
         [ "$OS" = "Darwin" ] && brew_want="$brew_want bash" ;;
  *) ok "bash ${BASH_VERSION%%(*}" ;;
esac

# The version above is the bash running THIS script. The installed scripts say
# `#!/usr/bin/env bash`, which resolves against whatever PATH they are launched
# with — and tmux hooks and Claude Code subprocesses do not always inherit your
# interactive one. macOS ships bash 3.2 as /bin/bash, so on a minimal PATH the
# scripts would quietly run under it. Stamp the verified interpreter in instead.
STAMP_SHEBANG=0
sys_bash_major=$(/bin/bash -c 'echo ${BASH_VERSINFO[0]}' 2>/dev/null || echo 0)
if [ "${sys_bash_major:-0}" -lt 4 ]; then
  STAMP_SHEBANG=1
  BASH_BIN="${BASH:-$(command -v bash)}"
  ok "will pin the shebang to $BASH_BIN (system bash is ${sys_bash_major}.x)"
fi

if [ "$missing" = 1 ]; then
  if [ "$OS" = "Darwin" ] && [ -n "$brew_want" ]; then
    say ""
    say "  ${bold}brew install${rst}$brew_want"
  fi
  err "fix the above and re-run"
  exit 1
fi

# ----------------------------------------------------------------- scripts
step "Installing scripts to $PREFIX"
run "mkdir -p '$PREFIX'"

install_one() { # $1 source file, $2 mode
  local src="$1" mode="$2" name dst
  name=${src##*/}
  dst="$PREFIX/$name"
  if [ "$DRY" = 1 ]; then
    printf '  %swould:%s install %s\n' "$dim" "$rst" "$dst"
    return 0
  fi
  if [ "$STAMP_SHEBANG" = 1 ]; then
    sed "1s|^#!/usr/bin/env bash\$|#!$BASH_BIN|" "$src" >"$dst" || return 1
  else
    cp "$src" "$dst" || return 1
  fi
  chmod "$mode" "$dst"
  ok "$name"
}

for f in "$HERE"/bin/*; do
  name=${f##*/}
  # Source, not a script: compiled further down, never copied as-is.
  case "$name" in *.swift) continue ;; esac
  # Don't ship the other platform's bar plugin — it could never be invoked.
  case "$OS:$name" in
    Darwin:waybar-claude) continue ;;
  esac
  if [ "$name" = "cc-pane-state" ]; then
    install_one "$f" 644            # sourced, never executed
  else
    install_one "$f" 755
  fi
done

case ":$PATH:" in
  *":$PREFIX:"*) ok "$PREFIX is on your PATH" ;;
  *) warn "$PREFIX is not on your PATH — add: export PATH=\"$PREFIX:\$PATH\"" ;;
esac

# ------------------------------------------------------------ user config
step "Project directory"
count_repos() {
  find "$1" -maxdepth 2 -name .git -not -path '*/node_modules/*' 2>/dev/null \
    | wc -l | tr -d '[:space:]'
}

if [ -z "$PROJECTS" ]; then
  # Pick the candidate with the most checkouts, not merely the first that
  # exists: ~/Documents/project vs ~/Documents/projects is a coin flip, and on
  # macOS several of these exist as empty stubs.
  best="" best_n=0
  for guess in "$HOME/Documents/projects" "$HOME/Documents/project" "$HOME/Developer" \
               "$HOME/projects" "$HOME/code" "$HOME/src" "$HOME/dev" \
               "$HOME/repos" "$HOME/work"; do
    [ -d "$guess" ] || continue
    n=$(count_repos "$guess")
    if [ "${n:-0}" -gt "$best_n" ]; then best_n="$n"; best="$guess"; fi
  done
  PROJECTS="$best"
fi

if [ -n "$PROJECTS" ]; then
  # BSD wc right-justifies into a fixed-width field, so this needs the trim or
  # it prints "(      79 repos)".
  count=$(count_repos "$PROJECTS")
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
  warn "no projects directory found — re-run with --projects <dir>,"
  warn "or set PJ_ROOT in $CONF_DIR/project-grid/config"
fi

# ------------------------------------------------------------------ claude
if [ "$DO_CLAUDE" = 1 ]; then
  step "Wiring Claude Code"
  hook="$PREFIX/cc-hook-state"
  sl="$PREFIX/cc-statusline"
  SL_STASH="$CONF_DIR/project-grid/prev-statusline.json"

  if [ ! -f "$CLAUDE_SETTINGS" ]; then
    run "mkdir -p '$HOME/.claude'"
    run "printf '{}\n' > '$CLAUDE_SETTINGS'"
    ok "created $CLAUDE_SETTINGS"
  fi

  if ! jq -e . "$CLAUDE_SETTINGS" >/dev/null 2>&1; then
    err "$CLAUDE_SETTINGS is not valid JSON — fix it first, this would make things worse"
    exit 1
  fi

  prev_sl=$(jq -r '.statusLine.command // empty' "$CLAUDE_SETTINGS" 2>/dev/null)
  foreign_sl=0
  [ -n "$prev_sl" ] && [ "$prev_sl" != "$sl" ] && foreign_sl=1

  # A status line is not ours to take silently. project-grid needs it — the pane
  # border renders what cc-statusline publishes, so without it the border falls
  # back to a repo name and a git branch, with no state badge, model, context or
  # task. Say so, then let the user decide.
  if [ "$foreign_sl" = 1 ] && [ "$KEEP_SL" = 0 ] && [ "$REPLACE_SL" = 0 ]; then
    warn "Claude Code already has a status line:"
    printf '      %s%.90s…%s\n' "$dim" "$prev_sl" "$rst"
    warn "project-grid needs its own: the pane border shows what cc-statusline publishes."
    if [ -t 0 ]; then
      printf '    Replace it? Yours is saved and put back on uninstall. [y/N] '
      read -r ans
      case "$ans" in [yY]*) REPLACE_SL=1 ;; *) KEEP_SL=1 ;; esac
    else
      warn "not a terminal — keeping yours. Re-run with --replace-statusline to switch."
      KEEP_SL=1
    fi
  fi

  set_sl=true
  [ "$KEEP_SL" = 1 ] && set_sl=false

  backup="$CLAUDE_SETTINGS.bak.$(date +%s)"
  new=$(jq \
    --arg sl "$sl" --arg h "$hook" --argjson setsl "$set_sl" '
    # true if any hook already registered on this event runs the command
    def has_cmd($event; $cmd):
      ([ (.hooks[$event] // [])[] | (.hooks // [])[] | .command ] | any(. == $cmd));
    def add_hook($event; $matcher; $cmd):
      if has_cmd($event; $cmd) then .
      else .hooks[$event] = ((.hooks[$event] // []) +
        [ (if $matcher == "" then {hooks: [{type:"command", command:$cmd, timeout:5}]}
           else {matcher:$matcher, hooks:[{type:"command", command:$cmd, timeout:5}]} end) ])
      end;
    (if $setsl then .statusLine = {type:"command", command:$sl, padding:0, refreshInterval:10}
     else . end)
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

  if [ "$DRY" = 1 ]; then
    printf '  %swould:%s back up to %s and add 5 hooks%s\n' "$dim" "$rst" \
      "${backup##*/}" "$([ "$set_sl" = true ] && printf ' + set the status line')"
    [ "$foreign_sl" = 1 ] && [ "$set_sl" = true ] && \
      printf '  %swould:%s stash your status line in %s\n' "$dim" "$rst" "$SL_STASH"
  else
    cp "$CLAUDE_SETTINGS" "$backup"
    # Stash before overwriting, and only when it is genuinely someone else's —
    # re-running must not clobber the stash with our own command.
    if [ "$foreign_sl" = 1 ] && [ "$set_sl" = true ]; then
      mkdir -p "$CONF_DIR/project-grid" 2>/dev/null
      if jq -e '.statusLine' "$CLAUDE_SETTINGS" >"$SL_STASH" 2>/dev/null; then
        ok "saved your status line to ${SL_STASH##*/}"
      else
        rm -f "$SL_STASH" 2>/dev/null
      fi
    fi
    printf '%s\n' "$new" >"$CLAUDE_SETTINGS"
    ok "backed up to ${backup##*/}"
    if [ "$set_sl" = true ]; then
      ok "status line -> cc-statusline"
    else
      warn "status line left as yours — the border will show only repo and git"
      warn "to switch later: ./install.sh --replace-statusline"
    fi
    ok "hooks -> cc-hook-state (UserPromptSubmit, PreToolUse, Notification, Stop, SessionEnd)"
  fi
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

# ---------------------------------------------------------------- menubar
if [ "$DO_MENUBAR" = 1 ]; then
  step "Building the menu bar indicator"
  AGENT_DIR="$HOME/Library/LaunchAgents"
  PLIST="$AGENT_DIR/${MENUBAR_LABEL}.plist"

  if [ "$DRY" = 1 ]; then
    printf '  %swould:%s compile bin/cc-menubar.swift -> %s/cc-menubar\n' "$dim" "$rst" "$PREFIX"
    printf '  %swould:%s write %s and load it\n' "$dim" "$rst" "$PLIST"
  else
    # Stop any running copy first: overwriting a binary that is executing fails
    # with ETXTBSY, and a re-install is the common case.
    launchctl bootout "gui/$(id -u)/$MENUBAR_LABEL" >/dev/null 2>&1
    pkill -x cc-menubar >/dev/null 2>&1
    sleep 0.3

    if swiftc -O -o "$PREFIX/cc-menubar" "$HERE/bin/cc-menubar.swift" \
         2>/tmp/cc-menubar-build.log; then
      chmod 755 "$PREFIX/cc-menubar"
      ok "compiled cc-menubar"
    else
      err "compiling cc-menubar failed — see /tmp/cc-menubar-build.log"
      head -5 /tmp/cc-menubar-build.log | sed 's/^/      /'
      exit 1
    fi

    mkdir -p "$AGENT_DIR"
    cat >"$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>${MENUBAR_LABEL}</string>
  <key>ProgramArguments</key>
  <array><string>${PREFIX}/cc-menubar</string></array>
  <key>RunAtLoad</key><true/>
  <!-- Restart on a crash, but not on a clean exit: Quit in the menu is a
       deliberate act and launchd must not immediately undo it. -->
  <key>KeepAlive</key>
  <dict><key>SuccessfulExit</key><false/></dict>
  <key>ProcessType</key><string>Interactive</string>
  <key>StandardErrorPath</key><string>/tmp/cc-menubar.log</string>
</dict>
</plist>
EOF
    ok "wrote ${PLIST##*/}"

    if launchctl bootstrap "gui/$(id -u)" "$PLIST" >/dev/null 2>&1 \
       || launchctl load -w "$PLIST" >/dev/null 2>&1; then
      ok "loaded — the indicator starts at login"
    else
      warn "could not load the agent; start it by hand: $PREFIX/cc-menubar &"
    fi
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
say "  Reload tmux config:   tmux source-file \"${TMUX_CONF:-$CONF_DIR/tmux/tmux.conf}\""
say "  Then start a ${bold}new${rst} Claude session — hooks and the status line load at startup."
say ""
say "  ${bold}pj${rst}                 pick projects, open them side by side"
say "  ${bold}prefix + Space${rst}     jump to whichever pane is waiting on you"
say "  ${bold}prefix + o${rst}         open this pane's repo in your editor"
if [ "$OS" = "Darwin" ]; then
  say "  ${bold}prefix + z${rst}         zoom this pane (Alt+z needs Option remapped in your terminal)"
  if [ "$DO_MENUBAR" = 1 ]; then
    say "  ${bold}menu bar${rst}           click the ✻ for every pane; each row jumps to it"
  else
    say "  ${dim}menu-bar indicator not installed — re-run with --menubar${rst}"
  fi
else
  say "  ${bold}Alt + z${rst}            zoom this pane"
  [ "$DO_WAYBAR" = 0 ] && say "  ${dim}desktop bar not installed — re-run with --waybar${rst}"
  [ "$DO_HYPR" = 0 ]   && say "  ${dim}Hyprland binding not installed — re-run with --hypr${rst}"
fi
