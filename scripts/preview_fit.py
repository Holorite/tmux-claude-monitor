#!/usr/bin/env python3
"""Fit a `capture-pane -e` dump of a wide pane into a narrow, wrapping fzf preview.

Claude's TUI is drawn for the full pane width, which is usually much wider than
the preview. Letting fzf wrap everything turns full-width rules into stray rows
of dashes and interleaves side panels with the transcript. This filter:

  - detects a right-hand side panel (a column many overlong lines resume at
    after a gap) and drops everything from that column on;
  - truncates an overlong line whose overflow is only whitespace/box drawing;
  - leaves real text overlong, for fzf to wrap.

Width comes from $FZF_PREVIEW_COLUMNS. ANSI SGR sequences are preserved.
"""
import os
import re
import sys
import unicodedata
from collections import Counter

ESC = re.compile(r"\x1b\[[0-9;:?]*[A-Za-z]|\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)")
RESET = "\x1b[0m"
MIN_PANEL_COL = 30  # a "panel" starting further left is just indented text


def cells(line):
    """Split a line into [escapes_before, char, width] cells (+ trailing escapes)."""
    out, pending, pos = [], "", 0
    for m in ESC.finditer(line):
        for ch in line[pos:m.start()]:
            out.append([pending, ch, width(ch)])
            pending = ""
        pending += m.group()
        pos = m.end()
    for ch in line[pos:]:
        out.append([pending, ch, width(ch)])
        pending = ""
    return out, pending


def width(ch):
    if unicodedata.combining(ch):
        return 0
    return 2 if unicodedata.east_asian_width(ch) in "WF" else 1


def is_decoration(ch):
    return ch.isspace() or 0x2500 <= ord(ch) <= 0x259F


def columns(cs):
    """Visible start column of each cell."""
    col, starts = 0, []
    for c in cs:
        starts.append(col)
        col += c[2]
    return starts, col


def panel_column(parsed, cols):
    """Column a right-hand side panel starts at, or None.

    A panel needs rows that are blank up to its column (panel-only rows: prose
    and tables don't indent that far). Overlong lines resuming there after a
    2+ space gap add votes. Requiring both keeps a multi-column listing (`ls`
    output, tables) from reading as a panel.
    """
    lead, gap = Counter(), Counter()
    for cs, _ in parsed:
        starts, total = columns(cs)
        first = next((i for i, c in enumerate(cs) if not c[1].isspace()), None)
        if first is None:
            continue
        if starts[first] >= MIN_PANEL_COL:
            lead[starts[first]] += 1
        if total <= cols:
            continue
        gap.update({starts[i] for i in range(max(first, 2), len(cs))
                    if not cs[i][1].isspace() and cs[i - 1][1] == " " and cs[i - 2][1] == " "
                    and starts[i] >= MIN_PANEL_COL})
    scored = [(2 * n + gap[c], c) for c, n in lead.items() if n >= 2]
    if not scored:
        return None
    score, col = max(scored)
    return col if score >= 6 else None


def render(cs, trailing, end=None):
    """Re-emit cells up to visible column `end` (None = all), trailing blanks dropped."""
    starts, _ = columns(cs)
    keep = [c for c, s in zip(cs, starts) if end is None or s < end]
    while keep and keep[-1][1].isspace():
        keep.pop()
    text = "".join(p + ch for p, ch, _ in keep)
    return text + (RESET if end is not None else trailing)


def main():
    cols = int(os.environ.get("FZF_PREVIEW_COLUMNS") or 80)
    parsed = [cells(l) for l in sys.stdin.read().split("\n")]
    panel = panel_column(parsed, cols)
    out = []
    for cs, trailing in parsed:
        starts, total = columns(cs)
        # Cut at the panel when the line has a gap there (text running across
        # the panel column is full-width text, not panel).
        if panel is not None and total > panel:
            i = next((i for i, s in enumerate(starts) if s >= panel), len(cs))
            if i >= 1 and cs[i - 1][1] == " ":
                cs = cs[:i]
                trailing = RESET
                starts, total = columns(cs)
        if total > cols and all(is_decoration(c[1]) for c, s in zip(cs, starts) if s >= cols):
            out.append(render(cs, trailing, cols))
        else:
            out.append(render(cs, trailing))
    sys.stdout.write("\n".join(out))


if __name__ == "__main__":
    main()
