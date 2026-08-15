# Project Grid

Run Claude Code across several repos at once, in one terminal, and know at a
glance which one needs you.

Each tmux pane's border becomes a heads-up display: which project it is, what
Claude is doing in it, which model and effort level, git branch and dirty state,
how full the context window is, and what it's currently working on.

```
● api-gateway  opus·1m·xhigh✻  feat/rate-limits +2  42%  2m18s  wiring up the rate limiter
 ● NEEDS YOU  billing  sonnet·high✻  main  88%  refactor invoice export
○ web-app  opus·1m·xhigh✻  hotfix/…pdf-render-order  12%  chasing the pdf render bug
```

The middle pane is blocked on a permission prompt. `prefix + Space` jumps
straight to it.

## Why

Running one Claude session is easy. Running four is not — they finish at
different times, block on different things, and a terminal full of scrollback
tells you nothing until you read all of it. This puts the answer in the pane
border, where it costs no attention.

## What you get

- **A per-pane HUD** — repo, Claude's state, model, effort, thinking/fast flags,
  branch with dirty counts and ahead/behind, context usage, turn duration, and
  Claude's own summary of the current task.
- **`pj`** — pick repos with `fzf`, open them side by side as Claude panes.
- **Jump to what's blocked** — one key goes to whichever pane is waiting,
  permission prompts first.
- **Click through to your editor** — double-click a pane's title bar to raise
  that repo's VS Code window, or open one if there isn't one.
- **A desktop indicator** *(optional)* — a waybar pill on Linux or a menu bar
  item on macOS, invisible until Claude is running, then naming the repo that's
  waiting. On macOS every row in its menu jumps straight to that pane.

## Requirements

Linux and macOS. The core is plain tmux and behaves identically on both; only
the desktop indicator and the editor-focusing differ.

| | |
|---|---|
| **tmux 3.2+** | needs `pane-border-lines` and `display-popup` |
| **bash 4.2+** | macOS ships 3.2 — `brew install bash` |
| **jq**, **git** | required |
| **GNU `timeout`** | required — on macOS via `brew install coreutils` |
| **Claude Code** | the HUD reads its status line and hooks |
| `fzf` | optional — for the `pj` picker |
| Hyprland + waybar | optional — Linux desktop bits |
| `swiftc` | optional — macOS menu bar indicator; ships with the Command Line Tools |

`timeout` is not optional even though its absence looks like it. Every git
lookup and hook read is time-boxed with it, and without it those calls fail as a
unit rather than degrading: the git segment silently disappears from the border,
and **`● NEEDS YOU` silently becomes `● YOUR TURN`** — the one badge you most
need to trust. `install.sh` checks for it.

On macOS, everything you need:

```sh
brew install tmux bash jq fzf coreutils
```

The menu bar indicator needs no extra package — it is a small Swift binary
compiled at install time by the `swiftc` that comes with the Command Line
Tools (`xcode-select --install`).

## Install

```sh
git clone https://github.com/USER/project-grid
cd project-grid
./install.sh                  # scripts + Claude Code + tmux
./install.sh --menubar        # ...and the macOS menu bar indicator
./install.sh --waybar --hypr  # ...and the Linux desktop integration
```

`--dry-run` prints every change without making one. Re-running is safe: each
edit sits inside a marked block or is guarded by a check, so a second run
updates instead of duplicating.

The installer will:

1. copy the scripts to `~/.local/bin`
2. point Claude Code's status line and hooks at them, **preserving any hooks you
   already have** — it appends, never replaces
3. add a `# >>> project-grid >>>` block to your tmux config
4. write `~/.config/project-grid/config` with your projects directory

Then reload tmux (`prefix` + `:source-file ~/.config/tmux/tmux.conf`) and start
a **new** Claude session — hooks and the status line are read at startup, so
sessions already running won't have them.

### If you already have a Claude Code status line

project-grid needs to own `statusLine`: the pane border renders what
`cc-statusline` publishes, so without it the border falls back to a repo name
and a git branch — no state badge, model, context or task.

The installer will not take it silently. It shows you the command you have,
asks, and remembers your answer:

- **replace** — your old one is saved to
  `~/.config/project-grid/prev-statusline.json` and **put back by
  `./uninstall.sh`**
- **keep yours** — hooks are still installed, so the badge and the aggregate
  line work; the per-pane detail doesn't

Non-interactive runs keep yours by default. Force either way with
`--replace-statusline` / `--keep-statusline`.

> **Heads up:** the tmux block sets `status-right`. If you already set it, the
> installer warns you; keep yours by deleting that one line from the installed
> block and adding `#(~/.local/bin/cc-workspace-status)` to your own.

## Using it

Everything below assumes tmux's default `prefix` (`Ctrl+b`), or whatever yours is.

### Getting projects open

| | |
|---|---|
| `pj` | picker — `Tab` multi-selects, `Enter` opens them side by side |
| `pj api-gateway billing` | open those by name, no picker |
| `pj -a web-app` | add one more pane to this window |
| `pj -s api-gateway` | plain shell instead of Claude |
| `pj -l` | list every repo it can see |
| `prefix` + `p` | the picker, in a popup |
| `prefix` + `a` | add a repo, in a popup |

### While you work

| | |
|---|---|
| `prefix` + `Space` | jump to whichever pane is blocked on you |
| `prefix` + `o` | open this pane's repo in your editor |
| double-click a pane's title bar | same, for the pane you clicked |
| right-double-click a title bar | zoom that pane full-width and back |
| `Alt` + `z` | zoom the focused pane (Linux) |
| `prefix` + `z` | zoom the focused pane — use this on macOS, where iTerm and Terminal send `Option` as a compose key, so `Alt`+`z` types `Ω` and tmux never sees it |

## Reading the border

```
● api-gateway  opus·1m·xhigh✻  feat/rate-limits ~3+2↑1  42%  2m18s  wiring up the rate limiter
```

Left to right:

| Segment | Means |
|---|---|
| `●` `○` | state dot — green working, dim idle. Absent when no Claude runs in that pane. |
| `api-gateway` | the repo. Brighter and bold on the focused pane. |
| `opus·1m·xhigh` | model, context-window flag, effort — live, so it follows every `/model` and `/effort` |
| `✻` | thinking is on. `⚡` appears here for fast mode. |
| `feat/rate-limits` | branch. Long names keep the prefix and tail: `hotfix/…pdf-render-order` |
| `~3` `+2` `↑1` | changed tracked files, untracked files, commits ahead of upstream (`↓` behind) |
| `42%` | context used — amber from 60%, red from 85% |
| `2m18s` | how long the current turn has been running |
| `wiring up the…` | what Claude says it's working on, updated as the work moves |

| Badge | Means |
|---|---|
| `● NEEDS YOU` on amber | blocked on a permission prompt — nothing moves until you answer |
| `● YOUR TURN` on blue | finished, waiting on your reply |
| green `●` | working |
| dim `○` | Claude running, nothing in flight |
| no dot, just a name | a plain shell — no Claude here |

Narrow panes shed detail instead of truncating: the turn timer goes first, then
context, then git, then the model. The repo, the state and the task always survive.

## Configuration

`~/.config/project-grid/config` is sourced by `pj` and `cc-workspace`.
Environment variables still win over it.

```sh
: "${PJ_ROOT:=$HOME/code}"              # where pj looks for git checkouts
: "${CC_WORKSPACE_SESSION:=dev}"        # tmux session the workspace attaches to
```

`install.sh` picks `PJ_ROOT` by counting git checkouts under the usual layouts
(`~/Documents/projects`, `~/Developer`, `~/code`, …) and taking the fullest, so
an empty `~/src` stub doesn't win over the directory you actually use. Override
with `--projects <dir>`.

## How it works

Claude publishes; tmux and the desktop bar read. No daemon, no polling loop.

```
Claude Code ──statusLine──> cc-statusline ─┐
            ──hooks───────> cc-hook-state ─┴─> $CC_PANE_DIR/<pane>.{claude,state}
                                                          │
                     tmux pane-border-format ──> cc-pane-info ────────> the border
                     tmux status-right ───────> cc-workspace-status ──> the summary
                     waybar custom/claude ───> waybar-claude ────────> the pill (Linux)
                     launchd agent ───────> cc-menubar ────────> the menu bar (macOS)
```

`cc-pane-state` is sourced by every script and is the only place that knows
platform-specific facts: where `$CC_PANE_DIR` is, which `timeout` to use, and
how to nudge the bar. Everything else is shared.

- **`cc-statusline`** is Claude Code's `statusLine` command. It renders the
  in-pane line *and* writes model, effort, context, cost, task and rate limits
  to a file named after the tmux pane. Pure bash and one `jq` call — about 8ms,
  against ~300ms for a Node-based status line.
- **`cc-hook-state`** runs from the `UserPromptSubmit`, `PreToolUse`,
  `Notification`, `Stop` and `SessionEnd` hooks and records working / waiting /
  idle. It nudges tmux and the bar to repaint immediately rather than at the next
  tick.
- **`cc-pane-info`** reads both files, adds live git state, and fits the result
  to the pane width.
- **Staleness** is the safety net: if a pane's file hasn't been touched in 90
  seconds the HUD assumes Claude is gone and falls back to a plain shell label.
  Quitting Claude clears it immediately; closing a pane deletes its files.

Closing a pane is two cases, not one, because tmux reports them differently. A
pane whose shell exits fires `pane-exited`, which names it in `#{hook_pane}` —
note *not* `#{pane_id}`, which inside a hook is the **active** pane, so the
obvious one-liner clears a pane that is still running. A pane that is *killed*
fires `after-kill-pane` (or `window-unlinked` for a whole window) and names
nothing at all, so `cc-hook-state prune` asks tmux which panes remain and drops
the rest. It bails out rather than deleting anything if that query fails, so an
unreachable server never looks like "every pane closed".

## Uninstall

```sh
./uninstall.sh            # or --dry-run to see what would go
```

Removes the scripts, strips the marked blocks from your configs, and takes the
status line and hooks back out of Claude Code — leaving hooks you added
yourself in place, and **restoring the status line you had before installing**
if the installer replaced one. The one thing it won't do automatically is remove
the waybar module from `config.jsonc`; editing JSON-with-comments
programmatically is too easy to get wrong, so it tells you to delete those lines
by hand. The macOS menu bar indicator *is* removed automatically: the agent is
unloaded, its plist deleted and the binary removed.

## Troubleshooting

**The border only shows a repo name, but Claude is running.** That session
started before the config existed. Hooks and the status line load at startup —
quit and reopen Claude in that pane.

**The border is blank for a moment after splitting.** Normal. tmux runs the
border command asynchronously and the first paint lands empty.

**VS Code opens a new window instead of focusing.** On Linux, matching relies on
the window title ending `- <repo> - Visual Studio Code`; if you opened a
subfolder or a `.code-workspace`, the name won't match the repo directory. On
macOS the reuse is VS Code's own — it focuses the window already holding that
folder — so the same subfolder caveat applies for a different reason.

**`prefix + o` does nothing on macOS.** VS Code isn't installed where `cc-code`
looks. It tries the `Visual Studio Code`, `… - Insiders` and `VSCodium` app
bundles, then the `code` CLI. Install the shell command from VS Code's command
palette ("Shell Command: Install 'code' command in PATH").

**The git segment is missing from every border.** `timeout` isn't on `PATH`.
`brew install coreutils`, and check `install.sh` didn't warn you about it.

**Everything works in one pane but a second pane shows nothing.** Both panes'
Claude sessions must have started *after* the hooks were installed, and they must
agree on `$CC_PANE_DIR`. On macOS that is `~/.cache/cc-panes`, deliberately not
`$TMPDIR` — `$TMPDIR` differs between launch contexts, which would split the
state directory in two without any visible error.

**The waybar pill doesn't appear.** waybar doesn't reload its own config —
restart it from an interactive terminal (`omarchy restart waybar`, or
`pkill -x waybar && waybar &`). Note the `-x`: a bare `pkill waybar` also
matches things like `waybar-airpod` and a realtime signal will kill them.

**The menu bar item doesn't appear.** It draws only when a Claude pane is
reporting in — that is the point. Check the agent is up with
`launchctl list | grep cc-menubar`, and read `/tmp/cc-menubar.log`. Start it by
hand with `~/.local/bin/cc-menubar &` to see errors directly.

**Why a menu bar item and not sketchybar?** sketchybar replaces the menu bar, so
it competes with it for the same strip. Drawing over a fullscreen window there
needs `topmost=on`, which also makes the bar swallow every click in whatever
strip it covers — the menu bar on a desktop space, an app's tab bar if you
offset it down. No placement avoids both. macOS reveals a real status item along
with the menu bar, fullscreen included, and never lets it steal a click.

**Everything looks stale.** Clear the state directory; it rebuilds within
seconds. On Linux `rm -f "$XDG_RUNTIME_DIR"/cc-panes/*`, on macOS
`rm -f ~/.cache/cc-panes/*`.

## License

MIT. See [LICENSE](LICENSE).
