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
  that repo's VS Code window (Hyprland), or open one if there isn't one.
- **A desktop indicator** *(optional)* — a waybar pill that stays invisible
  until Claude is running, then names the repo that's waiting.

## Requirements

| | |
|---|---|
| **tmux 3.2+** | needs `pane-border-lines` and `display-popup` |
| **bash 4.2+** | macOS ships 3.2 — `brew install bash` |
| **jq**, **git** | required |
| **Claude Code** | the HUD reads its status line and hooks |
| `fzf` | optional — for the `pj` picker |
| Hyprland + waybar | optional — for the desktop bits |

The core is plain tmux and works anywhere. Hyprland and waybar integration are
opt-in; without them you lose the desktop pill and window-focusing, and
everything else behaves the same.

## Install

```sh
git clone https://github.com/USER/project-grid
cd project-grid
./install.sh                  # scripts + Claude Code + tmux
./install.sh --waybar --hypr  # ...and the desktop integration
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
| `Alt` + `z` | zoom the focused pane |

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

## How it works

Claude publishes; tmux and waybar read. No daemon, no polling loop.

```
Claude Code ──statusLine──> cc-statusline ─┐
            ──hooks───────> cc-hook-state ─┴─> $XDG_RUNTIME_DIR/cc-panes/<pane>.{claude,state}
                                                          │
                        tmux pane-border-format ──> cc-pane-info ──> the border
                        waybar custom/claude ────> waybar-claude ──> the pill
```

- **`cc-statusline`** is Claude Code's `statusLine` command. It renders the
  in-pane line *and* writes model, effort, context, cost, task and rate limits
  to a file named after the tmux pane. Pure bash and one `jq` call — about 8ms,
  against ~300ms for a Node-based status line.
- **`cc-hook-state`** runs from the `UserPromptSubmit`, `PreToolUse`,
  `Notification`, `Stop` and `SessionEnd` hooks and records working / waiting /
  idle. It nudges tmux and waybar to repaint immediately rather than at the next
  tick.
- **`cc-pane-info`** reads both files, adds live git state, and fits the result
  to the pane width.
- **Staleness** is the safety net: if a pane's file hasn't been touched in 90
  seconds the HUD assumes Claude is gone and falls back to a plain shell label.
  Quitting Claude clears it immediately; closing a pane deletes its files.

## Uninstall

```sh
./uninstall.sh            # or --dry-run to see what would go
```

Removes the scripts, strips the marked blocks from your configs, and takes the
status line and hooks back out of Claude Code — leaving hooks you added
yourself in place. The one thing it won't do automatically is remove the waybar
module from `config.jsonc`; editing JSON-with-comments programmatically is too
easy to get wrong, so it tells you to delete those lines by hand.

## Troubleshooting

**The border only shows a repo name, but Claude is running.** That session
started before the config existed. Hooks and the status line load at startup —
quit and reopen Claude in that pane.

**The border is blank for a moment after splitting.** Normal. tmux runs the
border command asynchronously and the first paint lands empty.

**VS Code opens a new window instead of focusing.** Matching relies on the
window title ending `- <repo> - Visual Studio Code`. If you opened a subfolder
or a `.code-workspace`, the name won't match the repo directory.

**The waybar pill doesn't appear.** waybar doesn't reload its own config —
restart it from an interactive terminal (`omarchy restart waybar`, or
`pkill -x waybar && waybar &`). Note the `-x`: a bare `pkill waybar` also
matches things like `waybar-airpod` and a realtime signal will kill them.

**Everything looks stale.** `rm -f "$XDG_RUNTIME_DIR"/cc-panes/*` — it rebuilds
within seconds.

## License

MIT. See [LICENSE](LICENSE).
