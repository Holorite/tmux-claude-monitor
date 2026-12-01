#!/usr/bin/env bash
# tmux-claude-monitor — track Claude Code sessions running in tmux panes and
# surface their state (working / waiting / done / watching) in the status line, an fzf
# overview popup, and a jump-to-attention key.
#
# TPM entrypoint: resolve our own directory and bind the popup/next keys from
# @claude_monitor_* options to the absolute script paths (scripts must be called
# by absolute path — the status/hook callers run outside this shell's scope).
#
# This entrypoint intentionally does NOT modify status-right; adding the segment
# is left to the user (see README) so it composes with any status-line setup.
CURRENT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPTS="$CURRENT_DIR/scripts"

opt() {
    local val
    val=$(tmux show-option -gqv "$1" 2>/dev/null || true)
    [[ -n "$val" ]] && printf '%s' "$val" || printf '%s' "$2"
}

popup_key="$(opt "@claude_monitor_popup_key" "T")"
next_key="$(opt "@claude_monitor_next_key" "N")"

tmux bind-key "$popup_key" display-popup -E -w 80% -h 60% "$SCRIPTS/popup.sh"
tmux bind-key "$next_key"  run-shell "$SCRIPTS/next.sh"
