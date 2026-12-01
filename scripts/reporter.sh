#!/usr/bin/env bash
# Update the tracked state for the current tmux pane. Invoked by Claude Code
# hooks (see install-hooks.sh / the README) with $1 = the state:
#
#   working  UserPromptSubmit              — Claude is actively working
#   waiting  Notification/permission_prompt — genuinely blocked on your approval
#   done     Stop  and  Notification/idle_prompt — finished / idle-after-finish
#   gone     SessionEnd                    — session ended; forget this pane
#   watching (derived) `done` while this pane's Claude still has a background
#            Bash task or a watch.sh command running, e.g. a poll on an
#            external job; nothing to do yet
#
# The waiting/done split is deliberate: Claude emits an idle_prompt notification
# after it finishes a turn (even one that ended on a trivial question), which we
# treat as `done`, reserving the attention-grabbing `waiting` for real
# permission blocks. `gone` removes the pane's cache file so a pane that
# outlives its Claude session (you /exit'd back to the shell) doesn't linger.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=./helpers.sh
source "$SCRIPT_DIR/helpers.sh"

state="${1:-}"
[[ -z "$state" ]] && exit 0
[[ -z "${TMUX_PANE:-}" ]] && exit 0

cache_dir="$(cm_cache_dir)"
cache_file="$cache_dir/$TMUX_PANE"

# gone: drop the pane from tracking and refresh the bar.
if [[ "$state" == "gone" ]]; then
    rm -f "$cache_file"
    tmux refresh-client -S 2>/dev/null || true
    exit 0
fi

# A finished turn with a live background task is not done: Claude is waiting on it.
if [[ "$state" == "done" && -n "$(cm_waiting_on "$TMUX_PANE")" ]]; then
    state=watching
fi

mkdir -p "$cache_dir"
chmod 700 "$cache_dir" 2>/dev/null || true

# The pane's session:window.pane address, used by the popup/next to switch to it.
target=$(tmux display -p -t "$TMUX_PANE" \
    '#{session_name}:#{window_index}.#{pane_index}' 2>/dev/null) || exit 0

printf '%s\t%s\t%s\t%s\n' "$state" "$(date +%s)" "$PWD" "$target" >"$cache_file"
chmod 600 "$cache_file" 2>/dev/null || true

tmux refresh-client -S 2>/dev/null || true

# Optional notify seam: run a user-supplied command on each transition, with
# context in the environment. Empty by default (no-op) — the plugin ships no
# notifier of its own, so users wire this to ntfy/desktop/etc. as they like.
notify_cmd="$(tmux_opt "@claude_monitor_notify_command" "")"
if [[ -n "$notify_cmd" ]]; then
    CLAUDE_MONITOR_STATE="$state" \
    CLAUDE_MONITOR_TARGET="$target" \
    CLAUDE_MONITOR_CWD="$PWD" \
        bash -c "$notify_cmd" >/dev/null 2>&1 || true
fi
