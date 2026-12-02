#!/usr/bin/env bash
# fzf overview of tracked Claude panes; switches to the selection on enter.
# Bound to prefix + <popup_key> (default T) via `display-popup -E`.
#
# Improvements over a plain list: a live preview of each agent's pane (so you
# see what it's doing/asking without switching), an elapsed-in-state column, and
# rows sorted by attention priority (waiting > working > watching > done), most
# recent state change first within each. A
# watching pane shows what it waits on in place of the pane title. Degrades to a
# plain list when fzf is absent.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=./helpers.sh
source "$SCRIPT_DIR/helpers.sh"

# Preview callback: re-invoked by fzf as `$0 --preview <target>` to show the
# live tail of that pane. Kept as a subcommand so fzf can call back cheaply.
# -e keeps the pane's own colors (Claude's TUI is already styled). preview_fit.py
# trims full-width decoration and side panels so only real text wraps. Trailing
# blank rows below the TUI are dropped so `follow` lands on real content.
if [[ "${1:-}" == "--preview" ]]; then
    target="${2:-}"
    [[ -n "$target" ]] || exit 0
    lines="$(tmux_opt "@claude_monitor_preview_lines" "200")"
    fit() { if command -v python3 >/dev/null 2>&1; then "$SCRIPT_DIR/preview_fit.py"; else cat; fi; }
    tmux capture-pane -ept "$target" -S "-${lines}" 2>/dev/null | fit \
        | sed -e :a -e '/^\(\x1b\[[0-9;]*m\|[[:space:]]\)*$/{$d;N;ba' -e '}'
    exit 0
fi

cm_prefetch_opts
cache_dir="$(cm_cache_dir)"
[[ -d "$cache_dir" ]] || { echo "No Claude agents tracked." >&2; exit 0; }

shopt -s nullglob
files=("$cache_dir"/*)
[[ ${#files[@]} -eq 0 ]] && { echo "No Claude agents tracked." >&2; exit 0; }

# One list-panes for liveness, the foreground command and the title (Claude's
# current task subject), instead of a tmux call per pane.
panes=$(tmux list-panes -a -F '#{pane_id}'$'\t''#{pane_current_command}'$'\t''#{pane_title}' 2>/dev/null) \
    || { echo "tmux not running." >&2; exit 0; }
declare -A pane_cmd pane_title
while IFS=$'\t' read -r pid cmd title; do
    pane_cmd[$pid]=$cmd
    pane_title[$pid]=$title
done <<<"$panes"

# cwd -> short name, memoized within this run (panes often share a cwd).
declare -A short_of

show_elapsed="$(tmux_opt "@claude_monitor_show_elapsed" "on")"
# ctrl-/ toggles between the two preview layouts.
preview_window="$(tmux_opt "@claude_monitor_preview_window" "right:60%:wrap:follow")"
preview_alt="$(tmux_opt "@claude_monitor_preview_window_alt" "down:70%:wrap:follow")"

# Attention priority for sorting: waiting(0) > working(1) > watching(2) > done(3) > other(4).
prio() { case "$1" in waiting) echo 0 ;; working) echo 1 ;; watching) echo 2 ;; done) echo 3 ;; *) echo 4 ;; esac ; }

rows=() paths=() titles=() pathw=0
now="$(date +%s)"
for f in "${files[@]}"; do
    pane_id="${f##*/}"
    # Prune dead panes and panes that outlived their Claude session (see status.sh).
    if [[ ! -v "pane_cmd[$pane_id]" ]] || ! cm_pane_runs_claude "$pane_id" "${pane_cmd[$pane_id]}"; then
        rm -f "$f"
        continue
    fi
    IFS=$'\t' read -r state epoch cwd target <"$f" || continue
    state="$(cm_state "$pane_id" "$state")"
    icon="$(cm_icon "$state")"
    [[ -v "short_of[$cwd]" ]] || short_of[$cwd]="$(cm_short_path "$cwd")"
    short="${short_of[$cwd]}"
    title="${pane_title[$pane_id]:-}"
    if [[ "$state" == "watching" ]]; then
        title="$(cm_waiting_on "$pane_id" | paste -sd ';' -)"
    fi
    elapsed=""
    [[ "$show_elapsed" == "on" ]] && elapsed="$(cm_elapsed "$epoch")"
    # col1 = target (used by fzf {1} for preview + switch); col2 = sort key:
    # priority, then age in state (so the most recent change sorts first).
    [[ "$epoch" =~ ^[0-9]+$ ]] || epoch=0
    age=$(( now - epoch )); (( age < 0 )) && age=0
    rows+=("$(printf '%s\t%s%012d\t%s %-8s\t%-5s' \
        "$target" "$(prio "$state")" "$age" "$icon" "$state" "$elapsed")")
    paths+=("$short"); titles+=("$title")
    (( ${#short} > pathw )) && pathw=${#short}
done
# Path column padded to the widest name, so titles line up.
for i in "${!rows[@]}"; do
    rows[i]+="$(printf '\t%-*s\t%s' "$pathw" "${paths[i]}" "${titles[i]}")"
done

[[ ${#rows[@]} -eq 0 ]] && { echo "No live Claude agents." >&2; exit 0; }

# Sort by priority + age (col2), then present without the target/sort helper columns.
mapfile -t rows < <(printf '%s\n' "${rows[@]}" | sort -t$'\t' -k2,2n)

# No fzf: print a plain list and exit (still useful, just not interactive).
if ! command -v fzf >/dev/null 2>&1; then
    printf '%s\n' "${rows[@]}" | cut -f3-
    exit 0
fi

selected=$(printf '%s\n' "${rows[@]}" | fzf \
    --layout=reverse \
    --no-sort \
    --disabled \
    --prompt='claude > ' \
    --header='j/k nav · i filter · / search · ^/ layout · enter switch · q quit' \
    --delimiter=$'\t' --with-nth=3.. \
    --preview "$0 --preview {1}" \
    --preview-window="$preview_window" \
    --bind "ctrl-/:change-preview-window($preview_alt|$preview_window)" \
    --bind 'focus:transform-preview-label:echo " {1} "' \
    --bind 'j:down' \
    --bind 'k:up' \
    --bind 'g:first' \
    --bind 'G:last' \
    --bind 'q:abort' \
    --bind 'i:enable-search+change-prompt(filter > )+unbind(j,k,g,G,q,i)+rebind(esc)' \
    --bind '/:enable-search+change-prompt(filter > )+unbind(j,k,g,G,q,i,/)+rebind(esc)' \
    --bind 'esc:disable-search+change-prompt(claude > )+clear-query+rebind(j,k,g,G,q,i,/)+unbind(esc)' \
) || exit 0

target=$(printf '%s' "$selected" | cut -f1)
[[ -n "$target" ]] || exit 0

session="${target%%:*}"
tmux switch-client -t "$session" 2>/dev/null || true
tmux select-pane -t "$target" 2>/dev/null || true
