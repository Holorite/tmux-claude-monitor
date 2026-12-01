#!/usr/bin/env bash
# Shared helpers for tmux-claude-monitor scripts.
# Sourced by reporter.sh / status.sh / popup.sh / next.sh. Provides tmux-option
# getters (with defaults) and the cache directory, so every script agrees on
# configuration read from @claude_monitor_* options.
set -euo pipefail

# Read a tmux option, falling back to a default when unset/empty. Uses `-gqv`
# so a globally-set @claude_monitor_* option is returned; empty -> default.
# When tmux isn't reachable (hooks run outside tmux) the default is used.
tmux_opt() {
    local name="$1" default="${2:-}" val=""
    val=$(tmux show-option -gqv "$name" 2>/dev/null || true)
    [[ -n "$val" ]] && printf '%s' "$val" || printf '%s' "$default"
}

# Cache directory holding one file per tracked pane (state\tepoch\tcwd\ttarget).
cm_cache_dir() {
    tmux_opt "@claude_monitor_cache_dir" \
        "${XDG_CACHE_HOME:-$HOME/.cache}/claude-tmux-agents"
}

# Per-state glyphs and colors (colors are tmux #[fg=...] names or hex).
cm_icon()  { case "$1" in
    working) tmux_opt "@claude_monitor_icon_working" "󱐌" ;;
    waiting) tmux_opt "@claude_monitor_icon_waiting" "" ;;
    done)    tmux_opt "@claude_monitor_icon_done"    "✓" ;;
    watching) tmux_opt "@claude_monitor_icon_watching" "" ;;
    idle)    tmux_opt "@claude_monitor_icon_idle"    "󰒲" ;;
    *)       printf '?' ;;
  esac ; }

cm_color() { case "$1" in
    working) tmux_opt "@claude_monitor_color_working" "default" ;;
    waiting) tmux_opt "@claude_monitor_color_waiting" "default" ;;
    done)    tmux_opt "@claude_monitor_color_done"    "default" ;;
    watching) tmux_opt "@claude_monitor_color_watching" "default" ;;
    idle)    tmux_opt "@claude_monitor_color_idle"    "default" ;;
    *)       printf 'default' ;;
  esac ; }

# Directory of watch markers (<pane>.<pid>, holding a label); see watch.sh.
cm_watch_dir() { printf '%s/.watch' "$(cm_cache_dir)"; }

# Labels of the live watchers on a pane, one per line (empty: none). Prunes
# markers whose watcher died without cleaning up (e.g. SIGKILL).
cm_watch_labels() {
    local pane="${1:-}" f pid
    [[ -n "$pane" ]] || return 0
    for f in "$(cm_watch_dir)/$pane".*; do
        pid="${f##*.}"
        [[ -e "$f" && "$pid" =~ ^[0-9]+$ ]] || continue
        if kill -0 "$pid" 2>/dev/null; then
            head -1 "$f" 2>/dev/null || true
        else
            rm -f "$f"
        fi
    done
}

# The state to show for a pane: a `watching` entry whose watchers are all gone
# reads as `done` (the watcher was killed before it could reset the state).
cm_state() {
    local pane="$1" state="$2"
    if [[ "$state" == "watching" && -z "$(cm_watch_labels "$pane")" ]]; then
        state="done"
    fi
    printf '%s' "$state"
}

# Human-readable elapsed since an epoch second (e.g. 3s, 4m, 2h). Empty on bad
# input so callers can omit the column.
cm_elapsed() {
    local then="${1:-}" now delta
    [[ "$then" =~ ^[0-9]+$ ]] || { printf ''; return; }
    now=$(date +%s)
    delta=$(( now - then ))
    (( delta < 0 )) && delta=0
    if   (( delta < 60 ));   then printf '%ds' "$delta"
    elif (( delta < 3600 )); then printf '%dm' "$(( delta / 60 ))"
    else                          printf '%dh' "$(( delta / 3600 ))"
    fi
}

# Is Claude still the foreground process of this pane? Used to self-heal stale
# cache entries: a pane can outlive its Claude session (you /exit'd back to the
# shell, or Claude crashed without a SessionEnd hook), leaving an entry that no
# future event will correct. Consumers drop entries where this returns false.
# Matches @claude_monitor_process_name (default "claude") as a substring of the
# pane's current command, so wrappers/renames on other hosts can be configured.
# Returns true (keep) when tmux can't be queried, so we never wrongly prune.
cm_pane_runs_claude() {
    local pane="${1:-}" name cmd
    [[ -n "$pane" ]] || return 0
    name="$(tmux_opt "@claude_monitor_process_name" "claude")"
    cmd=$(tmux display -p -t "$pane" '#{pane_current_command}' 2>/dev/null) || return 0
    [[ -z "$cmd" ]] && return 0
    [[ "$cmd" == *"$name"* ]]
}
