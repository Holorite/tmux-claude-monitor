#!/usr/bin/env bash
# Shared helpers for tmux-claude-monitor scripts.
# Sourced by reporter.sh / status.sh / popup.sh / next.sh. Provides tmux-option
# getters (with defaults) and the cache directory, so every script agrees on
# configuration read from @claude_monitor_* options.
set -euo pipefail

# Read a tmux option, falling back to a default when unset/empty. Uses `-gqv`
# so a globally-set @claude_monitor_* option is returned; empty -> default.
# When tmux isn't reachable (hooks run outside tmux) the default is used.
# Values preloaded by cm_prefetch_opts win, so a loop over panes doesn't fork
# tmux per lookup (most calls run in $(...) subshells, so lazy memoizing can't).
declare -gA _CM_OPT=()
tmux_opt() {
    local name="$1" default="${2:-}" val=""
    if [[ -v "_CM_OPT[$name]" ]]; then
        val="${_CM_OPT[$name]}"
    else
        val=$(tmux show-option -gqv "$name" 2>/dev/null || true)
    fi
    [[ -n "$val" ]] && printf '%s' "$val" || printf '%s' "$default"
}

# Load every @claude_monitor_* option with one tmux call (format expansion
# inserts option values literally). Call once, in the main shell, before loops.
cm_prefetch_opts() {
    local names=(bg_pattern cache_dir path preview_lines preview_window preview_window_alt process_name show_elapsed
        icon_working icon_waiting icon_done icon_watching icon_idle
        color_working color_waiting color_done color_watching color_idle)
    local fmt="" n vals i
    for n in "${names[@]}"; do fmt+="#{@claude_monitor_$n}"$'\x1f'; done
    vals=$(tmux display -p "$fmt" 2>/dev/null) || return 0
    IFS=$'\x1f' read -r -a vals <<<"$vals"
    for i in "${!names[@]}"; do _CM_OPT[@claude_monitor_${names[i]}]="${vals[i]:-}"; done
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
    watching) tmux_opt "@claude_monitor_icon_watching" "" ;;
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

# PID of the Claude process in a pane: the pane's own process or one of its
# children whose command name matches @claude_monitor_process_name.
cm_claude_pid() {
    local pane="${1:-}" name pp c
    name="$(tmux_opt "@claude_monitor_process_name" "claude")"
    pp=$(tmux display -p -t "$pane" '#{pane_pid}' 2>/dev/null) || return 0
    [[ -n "$pp" ]] || return 0
    for c in "$pp" $(pgrep -P "$pp" 2>/dev/null); do
        if [[ "$(ps -o comm= -p "$c" 2>/dev/null)" == *"$name"* ]]; then
            printf '%s' "$c"
            return 0
        fi
    done
}

# Commands of the Claude Code background Bash tasks still running in a pane,
# one per line (truncated). A task is a direct child of the claude process
# whose command line matches @claude_monitor_bg_pattern (the Bash tool sources
# a shell snapshot first, which MCP servers and other children don't). The
# caller's own ancestors are skipped, so a hook invocation never counts itself.
cm_bg_labels() {
    local pane="${1:-}" cpid pattern self=" " p k args cmd
    cpid="$(cm_claude_pid "$pane")"
    [[ -n "$cpid" ]] || return 0
    pattern="$(tmux_opt "@claude_monitor_bg_pattern" "shell-snapshots/snapshot-")"
    p=$$
    while [[ "$p" =~ ^[0-9]+$ ]] && (( p > 1 )); do
        self+="$p "
        p=$(ps -o ppid= -p "$p" 2>/dev/null | tr -d ' ')
    done
    for k in $(pgrep -P "$cpid" 2>/dev/null); do
        [[ "$self" == *" $k "* ]] && continue
        args=$(ps -o args= -p "$k" 2>/dev/null) || continue
        [[ "$args" == *"$pattern"* ]] || continue
        # The Bash tool runs  ... && eval '<command>' < /dev/null && pwd -P ...
        cmd="${args#*"&& eval '"}"
        cmd="${cmd%%"' < /dev/null"*}"
        cmd="${cmd//"'\"'\"'"/\'}"
        cmd="${cmd%%$'\n'*}"
        printf '%s\n' "${cmd:0:60}"
    done
}

# What a finished pane is still waiting on, one label per line (empty: nothing).
# watch.sh markers win, since their labels are written for people; otherwise
# the pane's live background Bash tasks.
cm_waiting_on() {
    local labels
    labels="$(cm_watch_labels "${1:-}")"
    [[ -n "$labels" ]] || labels="$(cm_bg_labels "${1:-}")"
    printf '%s' "$labels"
}

# The state to show for a pane: a `watching` entry with nothing left to wait on
# reads as `done` (the watcher or task ended before Claude's next Stop).
cm_state() {
    local pane="$1" state="$2"
    if [[ "$state" == "watching" && -z "$(cm_waiting_on "$pane")" ]]; then
        state="done"
    fi
    printf '%s' "$state"
}

# Short name for a pane's cwd: the git repo it's in, not the full path.
# `repo` at the root, `repo/sub` one level down, `repo/…/leaf` deeper, and
# `repo@worktree` in a linked worktree. Submodules roll up to their
# superproject. Outside git: the basename. @claude_monitor_path 'full' keeps
# the old ~-relative path.
#
# Found by walking up to the nearest .git rather than asking git: no forks,
# just a few stats, so it's cheap enough to recompute on every popup and never
# goes stale. A .git *file* is a linked worktree (gitdir .../.git/worktrees/x)
# or a submodule (gitdir .../.git/modules/x, keep walking to the superproject).
cm_short_path() {
    local dir="$1" d="$1" rel="" name="" gitdir main
    if [[ "$(tmux_opt "@claude_monitor_path" "repo")" == "full" ]]; then
        printf '%s' "${dir/#$HOME/~}"; return
    fi
    while [[ -n "$d" ]]; do
        if [[ -d "$d/.git" ]]; then
            name="${d##*/}"; break
        elif [[ -f "$d/.git" ]]; then
            gitdir=""
            IFS= read -r gitdir <"$d/.git" 2>/dev/null || true
            gitdir="${gitdir#gitdir: }"
            if [[ "$gitdir" == */.git/worktrees/* ]]; then
                [[ "$gitdir" == /* ]] || gitdir="$d/$gitdir"
                main="${gitdir%%/.git/worktrees/*}"
                name="${main##*/}@${d##*/}"; break
            elif [[ "$gitdir" != */.git/modules/* ]]; then
                name="${d##*/}"; break
            fi
        fi
        rel="${d##*/}${rel:+/$rel}"
        d="${d%/*}"
    done
    if [[ -z "$name" ]]; then
        printf '%s' "${dir##*/}"; return
    fi
    if [[ "$rel" == */* ]]; then name+="/…/${rel##*/}"
    elif [[ -n "$rel" ]]; then name+="/$rel"
    fi
    printf '%s' "$name"
}

# Human-readable elapsed since an epoch second (e.g. 3s, 4m, 2h). Empty on bad
# input so callers can omit the column.
cm_elapsed() {
    local then="${1:-}" now delta
    [[ "$then" =~ ^[0-9]+$ ]] || { printf ''; return; }
    printf -v now '%(%s)T' -1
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
    if [[ $# -ge 2 ]]; then cmd="$2"
    else cmd=$(tmux display -p -t "$pane" '#{pane_current_command}' 2>/dev/null) || return 0
    fi
    [[ -z "$cmd" ]] && return 0
    [[ "$cmd" == *"$name"* ]]
}
