#!/usr/bin/env bash
# Run a long blocking command for Claude and label its pane's `watching` state.
# Any Claude Code background Bash task already shows as `watching` (see
# cm_bg_labels); wrapping it adds a readable, updatable label instead of the
# raw command, and works for commands that aren't Bash-tool children.
#
#   watch.sh "<label>" <cmd> [args...]
#
# Each live watcher is a marker file  <cache_dir>/.watch/<pane>.<pid>  holding
# its label. reporter.sh turns `done` into `watching` while one is alive; the
# popup shows the label. The command may rewrite its label (progress, ETA) via
# the file named in $CLAUDE_MONITOR_WATCH_LABEL; write a temp file and mv it.
# On exit the marker is removed and the pane goes back to `working`, since the
# harness is about to re-invoke Claude. Outside tmux it just runs the command.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=./helpers.sh
source "$SCRIPT_DIR/helpers.sh"

label="${1:-}"
[[ -n "$label" && $# -ge 2 ]] || { echo "usage: watch.sh <label> <cmd> [args...]" >&2; exit 2; }
shift
[[ -n "${TMUX_PANE:-}" ]] || exec "$@"

dir="$(cm_watch_dir)"
mkdir -p "$dir"
chmod 700 "$dir" 2>/dev/null || true
marker="$dir/$TMUX_PANE.$$"
printf '%s\n' "$label" >"$marker"

cleanup() {
    rm -f "$marker" "$marker".*
    "$SCRIPT_DIR/reporter.sh" working || true
}
trap cleanup EXIT
trap 'exit 143' TERM INT HUP

rc=0
CLAUDE_MONITOR_WATCH_LABEL="$marker" "$@" || rc=$?
exit "$rc"
