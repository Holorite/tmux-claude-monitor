# tmux-claude-monitor

Track [Claude Code](https://claude.com/claude-code) sessions running across your
tmux panes and surface their state at a glance:

- **Status-line segment** — `󱐌2 1 ✓3 1` (working / waiting / done /
  watching) counts, or a
  lone `󰒲` when nothing is tracked.
- **Overview popup** (`prefix + T`) — an fzf picker of every tracked pane with a
  **live preview** of what each agent is doing, an elapsed-in-state column, and
  rows sorted by attention priority. Enter switches to the pane.
- **Jump-to-attention** (`prefix + N`) — hop straight to the pane that most needs
  you (waiting first, then done).

State is driven by Claude Code hooks, so it's push-based and immediate — no
polling.

## How states are decided

| State | Hook | Meaning |
|-------|------|---------|
| `working` | `UserPromptSubmit` | actively working on your prompt |
| `waiting` | `Notification` / `permission_prompt` | **blocked on your approval** |
| `done` | `Stop`, and `Notification` / `idle_prompt` | finished / idle after finishing |
| `watching` | `Stop` while a `watch.sh` command runs | idle, waiting on an external job — nothing for you yet |
| *(removed)* | `SessionEnd` | session ended — the pane is forgotten |

The `waiting` vs `done` split matters: Claude emits an `idle_prompt` notification
after finishing a turn (even one that ended on a throwaway question), which is
treated as **done** — so only genuine permission blocks light up as `waiting`.
`SessionEnd` removes a pane from tracking, so a pane that outlives its Claude
session (you `/exit`ed back to the shell) doesn't linger as stale.

### Watching long jobs

A session that hands a long wait to a background task (a script polling CI, a
cluster job or a deploy, rather than a `/loop` that re-wakes Claude every few
minutes) would otherwise read as `done`. Wrap the blocking command in
`watch.sh` and the pane shows as `watching` until it exits:

```sh
~/.tmux/plugins/tmux-claude-monitor/scripts/watch.sh "ci:my-branch" ./wait-for-ci.sh
```

The popup shows the label in place of the pane title. The wrapped command can
update it (progress, ETA) by writing to the file named in
`$CLAUDE_MONITOR_WATCH_LABEL` (write a temp file and `mv` it over). When the
command exits the pane goes back to `working`, since its exit re-invokes Claude.
A watcher killed outright (no cleanup) is detected by pid and reads as `done`.
Outside tmux, `watch.sh` just runs the command.

## Requirements

- `tmux` and `bash`
- `fzf` — for the overview popup (without it, the popup prints a plain list)
- `jq` — only for the optional automatic hook install
- `bat` — optional, prettifies the popup preview (falls back to plain text)

## Install (TPM)

Add to `~/.tmux.conf`:

```tmux
set -g @plugin 'Holorite/tmux-claude-monitor'
```

Then `prefix + I` to install.

### 1. Wire up the Claude Code hooks

The plugin needs five hooks in `~/.claude/settings.json`. Run the installer to
merge them in (it backs the file up first, adds only missing entries, and never
touches your other hooks):

```sh
~/.tmux/plugins/tmux-claude-monitor/scripts/install-hooks.sh
```

Prefer to edit by hand? Print the snippet and paste it yourself:

```sh
~/.tmux/plugins/tmux-claude-monitor/scripts/install-hooks.sh --print
```

### 2. Add the status-line segment

The plugin doesn't modify your status line for you. Add the segment where you
want it:

```tmux
set -ag status-right "#(~/.tmux/plugins/tmux-claude-monitor/scripts/status.sh)"
```

## Configuration

All options are optional; defaults shown.

```tmux
set -g @claude_monitor_popup_key      'T'      # prefix + T -> overview popup
set -g @claude_monitor_next_key       'N'      # prefix + N -> jump to attention
set -g @claude_monitor_show_elapsed   'on'     # elapsed-in-state column in popup
set -g @claude_monitor_preview_lines  '200'    # lines of pane tail in the preview

# Glyphs and colors for the status segment / popup icons.
# Icon defaults are Nerd Font glyphs; override with any character(s) you like.
set -g @claude_monitor_icon_working   '󱐌'
set -g @claude_monitor_icon_waiting   ''
set -g @claude_monitor_icon_done      '✓'
set -g @claude_monitor_icon_watching  ''
set -g @claude_monitor_icon_idle      '󰒲'      # shown alone when nothing is tracked
# Colors default to your terminal's foreground; set any tmux color name or hex per state.
set -g @claude_monitor_color_working  'default'
set -g @claude_monitor_color_waiting  'default'
set -g @claude_monitor_color_done     'default'
set -g @claude_monitor_color_watching 'default'
set -g @claude_monitor_color_idle     'default'

# Cache directory (one file per tracked pane)
set -g @claude_monitor_cache_dir      "$HOME/.cache/claude-tmux-agents"
```

### Notifications (optional seam)

The plugin ships no notifier of its own, but exposes a hook: set
`@claude_monitor_notify_command` to any shell command and it runs on every state
transition, with context in the environment:

```tmux
set -g @claude_monitor_notify_command '~/bin/claude-notify'
```

The command receives:

- `CLAUDE_MONITOR_STATE` — `working` / `waiting` / `done` / `watching`
- `CLAUDE_MONITOR_TARGET` — the pane's `session:window.pane`
- `CLAUDE_MONITOR_CWD` — the pane's working directory

Example — push a phone notification only when an agent is blocked on you:

```sh
#!/usr/bin/env bash
[[ "$CLAUDE_MONITOR_STATE" == "waiting" ]] || exit 0
curl -d "Claude needs you: $CLAUDE_MONITOR_CWD" "https://ntfy.sh/your-topic"
```

## License

MIT — see [LICENSE](LICENSE).
