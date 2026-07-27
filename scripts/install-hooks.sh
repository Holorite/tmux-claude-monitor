#!/usr/bin/env bash
# Install (or print) the Claude Code hooks that drive tmux-claude-monitor.
#
# Claude hooks live in ~/.claude/settings.json, which a tmux plugin can't own.
# This helper merges the five hook entries into that file idempotently: it backs
# the file up first, appends only entries not already present (deduped by the
# command string), and never touches your other hooks. It ALWAYS prints the
# exact snippet too, so if you'd rather edit by hand (or lack jq) you can paste
# it yourself.
#
#   Usage:
#     install-hooks.sh            # auto-merge into ~/.claude/settings.json (needs jq)
#     install-hooks.sh --print    # print the snippet only, make no changes
#     install-hooks.sh --file P   # target settings file P instead of the default
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPORTER="$SCRIPT_DIR/reporter.sh"   # absolute: hooks run outside tmux

settings="$HOME/.claude/settings.json"
print_only=0
while [[ $# -gt 0 ]]; do
    case "$1" in
        --print) print_only=1; shift ;;
        --file)  settings="${2:?--file needs a path}"; shift 2 ;;
        *) echo "unknown arg: $1" >&2; exit 2 ;;
    esac
done

# The five (event, matcher, state) hooks. Empty matcher => top-level "" matcher.
# Notification splits into permission_prompt->waiting and idle_prompt->done so a
# finished-but-asking turn reads as done, not as an attention-needing wait.
hook_rows=(
    "UserPromptSubmit||working"
    "Stop||done"
    "Notification|permission_prompt|waiting"
    "Notification|idle_prompt|done"
    "SessionEnd||gone"
)

# Emit the snippet as pretty JSON (for --print and the always-on echo).
snippet_json() {
    local first=1
    printf '{\n  "hooks": {\n'
    # Group rows by event so each event is one array (Notification has two).
    local events=("UserPromptSubmit" "Stop" "Notification" "SessionEnd")
    local ei
    for ei in "${!events[@]}"; do
        local ev="${events[$ei]}"
        [[ $first -eq 1 ]] && first=0 || printf ',\n'
        printf '    "%s": [\n' "$ev"
        local rfirst=1 row
        for row in "${hook_rows[@]}"; do
            IFS='|' read -r e m s <<<"$row"
            [[ "$e" == "$ev" ]] || continue
            [[ $rfirst -eq 1 ]] && rfirst=0 || printf ',\n'
            printf '      { "matcher": "%s", "hooks": [ { "type": "command", "command": "%s %s" } ] }' \
                "$m" "$REPORTER" "$s"
        done
        printf '\n    ]'
    done
    printf '\n  }\n}\n'
}

echo "# Claude Code hook snippet for tmux-claude-monitor"
echo "# (reporter path: $REPORTER)"
snippet_json
echo

if [[ $print_only -eq 1 ]]; then
    exit 0
fi

if ! command -v jq >/dev/null 2>&1; then
    echo "jq not found — auto-merge unavailable. Paste the snippet above into $settings by hand." >&2
    exit 1
fi

mkdir -p "$(dirname "$settings")"
[[ -f "$settings" ]] || echo '{}' >"$settings"

backup="$settings.bak-$(date +%Y%m%d%H%M%S)"
cp "$settings" "$backup"
echo "Backed up $settings -> $backup"

# Merge each hook entry, deduped by (event, matcher, command). We add the entry
# only when no existing entry under that event has the same command string.
tmp=$(mktemp)
cp "$settings" "$tmp"
added=0
for row in "${hook_rows[@]}"; do
    IFS='|' read -r ev matcher state <<<"$row"
    cmd="$REPORTER $state"
    # jq: ensure .hooks[ev] is an array; append our entry unless a hook with the
    # same command already exists anywhere under that event.
    if jq -e --arg ev "$ev" --arg cmd "$cmd" '
        any(.hooks[$ev][]?.hooks[]?; .command == $cmd)
    ' "$tmp" >/dev/null 2>&1; then
        continue   # already present
    fi
    jq --arg ev "$ev" --arg matcher "$matcher" --arg cmd "$cmd" '
        .hooks = (.hooks // {})
        | .hooks[$ev] = ((.hooks[$ev] // []) + [
            { matcher: $matcher, hooks: [ { type: "command", command: $cmd } ] }
          ])
    ' "$tmp" >"$tmp.next"
    mv "$tmp.next" "$tmp"
    added=$((added+1))
done

if [[ $added -eq 0 ]]; then
    echo "All hooks already present — no changes made."
    rm -f "$tmp" "$backup"   # nothing changed; drop the redundant backup
    exit 0
fi

mv "$tmp" "$settings"
echo "Added $added hook(s) to $settings."
