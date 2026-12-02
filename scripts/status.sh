#!/usr/bin/env bash
# Print a tmux status-line
#
# Emits plain #[fg=...] color directives — no dependency on any theme. To show
# it, add to your status-right, e.g.:
#   set -ag status-right "#(~/.tmux/plugins/tmux-claude-monitor/scripts/status.sh)"
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=./helpers.sh
source "$SCRIPT_DIR/helpers.sh"
cm_prefetch_opts

cache_dir="$(cm_cache_dir)"

shopt -s nullglob
working=0; waiting=0; done_=0; watching=0

live_ids=$(tmux list-panes -a -F '#{pane_id}' 2>/dev/null) || exit 0

for f in "$cache_dir"/*; do
    pane_id="${f##*/}"
    # Prune entries whose pane is gone, or whose pane outlived its Claude
    # session (self-heals crashes / pre-config-change snapshots that no future
    # hook will correct).
    if ! grep -Fxq "$pane_id" <<<"$live_ids" || ! cm_pane_runs_claude "$pane_id"; then
        rm -f "$f"
        continue
    fi
    state=$(cut -f1 "$f" 2>/dev/null) || continue
    state=$(cm_state "$pane_id" "$state")
    case "$state" in
        working) working=$((working+1)) ;;
        waiting) waiting=$((waiting+1)) ;;
        done)    done_=$((done_+1)) ;;
        watching) watching=$((watching+1)) ;;
    esac
done

out=" "
[[ $working -gt 0 ]] && out+="#[fg=$(cm_color working)]$(cm_icon working)${working} "
[[ $waiting -gt 0 ]] && out+="#[fg=$(cm_color waiting)]$(cm_icon waiting)${waiting} "
[[ $watching -gt 0 ]] && out+="#[fg=$(cm_color watching)]$(cm_icon watching) ${watching} "
[[ $done_   -gt 0 ]] && out+="#[fg=$(cm_color done)]$(cm_icon done)${done_} "
# No tracked sessions at all: show the idle/sleeping glyph on its own.
[[ $((working + waiting + done_ + watching)) -eq 0 ]] && out+="#[fg=$(cm_color idle)]$(cm_icon idle) "
printf '%s' "$out"
