#!/usr/bin/env bash
# Print a tmux status-line segment summarizing Claude agent states across all
# panes: "⚡2 ⏸1 ✓3" with per-state colors. Reads the per-pane cache written by
# reporter.sh and prunes entries whose pane no longer exists (the `gone` state
# handles panes that outlive their session; this handles closed panes).
#
# Emits plain #[fg=...] color directives — no dependency on any theme. To show
# it, add to your status-right, e.g.:
#   set -ag status-right "#(~/.tmux/plugins/tmux-claude-monitor/scripts/status.sh)"
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=./helpers.sh
source "$SCRIPT_DIR/helpers.sh"

cache_dir="$(cm_cache_dir)"
[[ -d "$cache_dir" ]] || exit 0

shopt -s nullglob
working=0; waiting=0; done_=0

live_ids=$(tmux list-panes -a -F '#{pane_id}' 2>/dev/null) || exit 0

for f in "$cache_dir"/*; do
    pane_id=$(basename "$f")
    if ! grep -Fxq "$pane_id" <<<"$live_ids"; then
        rm -f "$f"
        continue
    fi
    state=$(cut -f1 "$f" 2>/dev/null) || continue
    case "$state" in
        working) working=$((working+1)) ;;
        waiting) waiting=$((waiting+1)) ;;
        done)    done_=$((done_+1)) ;;
    esac
done

out=""
[[ $working -gt 0 ]] && out+="#[fg=$(cm_color working)]$(cm_icon working)${working} "
[[ $waiting -gt 0 ]] && out+="#[fg=$(cm_color waiting)]$(cm_icon waiting) ${waiting} "
[[ $done_   -gt 0 ]] && out+="#[fg=$(cm_color done)]$(cm_icon done)${done_} "
printf '%s' "$out"
