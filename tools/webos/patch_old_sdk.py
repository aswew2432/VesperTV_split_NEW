#!/usr/bin/env python3
"""Rewrites the build copy's Dart sources for LG's older Flutter.

    python3 tools/webos/patch_old_sdk.py <lib directory in the build copy>

tools/webos/build.sh calls this on its private copy of the repository, after
make_pubspec.py. The app is written against Flutter 3.47; LG's flutter-webOS
SDK pins 3.38.10, so the few framework APIs the app uses that the SDK does
not have yet are translated into the ones it does have. Each translation is
the old API's own documented equivalent (the deprecation notes in Flutter's
source), so nothing here changes what the app does. The working tree is
never touched.

A rewrite that meets something it does not understand stops the build
instead of guessing: a wrong guess would ship a TV build that looks fine
and behaves differently.
"""

import os
import re
import sys

# ------------------------------------------------------------------ helpers


def fail(message):
    print("patch_old_sdk: " + message, file=sys.stderr)
    sys.exit(1)


def dart_files(root):
    for base, _dirs, names in os.walk(root):
        for name in sorted(names):
            if name.endswith(".dart"):
                yield os.path.join(base, name)


def close_of(text, open_index):
    """Index of the bracket that closes the one at open_index (-1: none)."""
    depth = 0
    i = open_index
    while i < len(text):
        c = text[i]
        if c in "([{":
            depth += 1
        elif c in ")]}":
            depth -= 1
            if depth == 0:
                return i
        elif c in "'\"":
            quote = c
            i += 1
            while i < len(text) and text[i] != quote:
                i += 2 if text[i] == "\\" else 1
        i += 1
    return -1


def top_level_args(text, start, end):
    """The arguments between start and end as (from, to) spans, split at the
    commas that are not inside brackets, strings or a nested argument list."""
    spans = []
    depth = 0
    i = start
    arg_start = start
    while i < end:
        c = text[i]
        if c in "([{":
            depth += 1
        elif c in ")]}":
            depth -= 1
        elif c in "'\"":
            quote = c
            i += 1
            while i < end and text[i] != quote:
                i += 2 if text[i] == "\\" else 1
        elif c == "," and depth == 0:
            spans.append((arg_start, i))
            arg_start = i + 1
        i += 1
    if text[arg_start:end].strip():
        spans.append((arg_start, end))
    return spans


def trimmed(text, span):
    """The span without the white space around it."""
    start, end = span
    while start < end and text[start].isspace():
        start += 1
    while end > start and text[end - 1].isspace():
        end -= 1
    return start, end


# ------------------------------------------------- TickerMode.valuesOf -> of

# Flutter 3.36 deprecated `TickerMode.of` for `TickerMode.valuesOf(context)`,
# which answers `enabled` (what the app reads) and `forceFrames`. The SDK's
# 3.38.10 has `of` only, and it is the same `enabled` value.
TICKER = re.compile(r"TickerMode\.valuesOf\(([^()]*)\)\.enabled")


def rewrite_ticker_mode(text):
    return TICKER.subn(r"TickerMode.of(\1)", text)


# ------------------------------------- scrollCacheExtent -> cacheExtent

# `scrollCacheExtent: ScrollCacheExtent.pixels(x)` (Flutter 3.41 and later)
# replaced `cacheExtent: x`; ScrollView itself still does
# `scrollCacheExtent ?? (cacheExtent != null ? ScrollCacheExtent.pixels(cacheExtent) : null)`.
CACHE = re.compile(r"scrollCacheExtent:\s*(?:const\s+)?ScrollCacheExtent\.pixels\(")

# A `show` list that names what the SDK does not have must go, or the import
# itself fails to resolve.
SHOW = re.compile(r"(import\s+'[^']+'\s+show\s+)([^;]*);")


def rewrite_cache_extent(text):
    count = 0
    while True:
        m = CACHE.search(text)
        if not m:
            break
        open_index = m.end() - 1
        close = close_of(text, open_index)
        if close < 0:
            fail("ScrollCacheExtent.pixels( is not closed")
        inner = " ".join(text[open_index + 1:close].split())
        if not inner:
            fail("ScrollCacheExtent.pixels() with nothing in it")
        text = text[:m.start()] + "cacheExtent: " + inner + text[close + 1:]
        count += 1
    if "ScrollCacheExtent" not in text:
        return text, count

    def fix_import(m):
        names = [n.strip() for n in m.group(2).split(",") if n.strip()]
        kept = [n for n in names if n != "ScrollCacheExtent"]
        if len(kept) == len(names):
            return m.group(0)
        if not kept:
            return ""
        return m.group(1) + ", ".join(kept) + ";"

    text = SHOW.sub(fix_import, text)
    if "ScrollCacheExtent" in text:
        fail("ScrollCacheExtent is still used in a way this script does not "
             "know: " + text[text.index("ScrollCacheExtent") - 60:text.index("ScrollCacheExtent") + 60])
    return text, count


# --------------------------------- SizeTransition.alignment -> axisAlignment

# Flutter 3.41 deprecated `axisAlignment` (a number along the animated axis)
# for `alignment` (an AlignmentGeometry). Its own migration note: vertical
# `axisAlignment` was `Alignment(-1.0, axisAlignment)`, horizontal
# `Alignment(axisAlignment, -1.0)`, so the number is the alignment's y or x.
SIZE_TRANSITION = re.compile(r"\bSizeTransition\(")
ALIGN_NAMED = re.compile(r"^Alignment\.(top|center|bottom)(left|center|right)?$", re.I)
ALIGN_CTOR = re.compile(r"^Alignment\(\s*(-?[\d.]+)\s*,\s*(-?[\d.]+)\s*\)$")
ALONG = {"top": "-1.0", "center": "0.0", "bottom": "1.0",
         "left": "-1.0", "right": "1.0"}


def align_number(expr, horizontal):
    """The old axisAlignment for a constant Alignment (or a choice between
    two of them); None when the expression is anything else."""
    expr = " ".join(expr.split())
    expr = re.sub(r"^const\s+", "", expr)
    if "??" in expr:
        return None
    # cond ? a : b  (one level; the parts must be constants themselves)
    depth = 0
    question = colon = -1
    i = 0
    while i < len(expr):
        c = expr[i]
        if c in "([{":
            depth += 1
        elif c in ")]}":
            depth -= 1
        elif depth == 0 and c == "?" and question < 0:
            question = i
        elif depth == 0 and c == ":" and question >= 0 and colon < 0:
            colon = i
        i += 1
    if question >= 0:
        if colon < 0:
            return None
        a = align_number(expr[question + 1:colon], horizontal)
        b = align_number(expr[colon + 1:], horizontal)
        if a is None or b is None:
            return None
        return expr[:question].strip() + " ? " + a + " : " + b
    m = ALIGN_NAMED.match(expr)
    if m:
        return (ALONG[m.group(2) or "center"] if horizontal
                else ALONG[m.group(1)])
    m = ALIGN_CTOR.match(expr)
    if m:
        return m.group(2) if horizontal else m.group(1)
    return None


def rewrite_size_transition(text):
    count = 0
    pos = 0
    while True:
        m = SIZE_TRANSITION.search(text, pos)
        if not m:
            break
        open_index = m.end() - 1
        close = close_of(text, open_index)
        if close < 0:
            fail("SizeTransition( is not closed")
        args = [trimmed(text, span)
                for span in top_level_args(text, open_index + 1, close)]
        horizontal = any(re.match(r"axis:\s*Axis\.horizontal\b", text[a:b])
                         for a, b in args)
        edits = []
        for a, b in args:
            named = re.match(r"alignment:\s*(.*)$", text[a:b], re.S)
            if not named:
                continue
            number = align_number(named.group(1), horizontal)
            if number is None:
                fail("SizeTransition(alignment: %s) is not a constant "
                     "Alignment this script can translate"
                     % " ".join(named.group(1).split()))
            edits.append((a, b, "axisAlignment: " + number))
        for a, b, replacement in reversed(edits):
            text = text[:a] + replacement + text[b:]
            count += 1
        pos = m.end()
    return text, count


# ---------------------------------------------------------------------- main

REWRITES = [
    ("TickerMode.valuesOf", rewrite_ticker_mode),
    ("scrollCacheExtent", rewrite_cache_extent),
    ("SizeTransition.alignment", rewrite_size_transition),
]


def main():
    if len(sys.argv) != 2:
        fail("usage: patch_old_sdk.py <lib directory>")
    root = sys.argv[1]
    if not os.path.isdir(root):
        fail("no such directory: " + root)
    totals = {name: 0 for name, _ in REWRITES}
    touched = 0
    for path in dart_files(root):
        with open(path, encoding="utf-8") as handle:
            original = handle.read()
        text = original
        for name, rewrite in REWRITES:
            text, count = rewrite(text)
            totals[name] += count
        if text != original:
            touched += 1
            with open(path, "w", encoding="utf-8") as handle:
                handle.write(text)
    print("patch_old_sdk: {} file(s) rewritten: {}".format(
        touched,
        ", ".join("{} x{}".format(name, count) for name, count in totals.items()),
    ))


if __name__ == "__main__":
    main()
