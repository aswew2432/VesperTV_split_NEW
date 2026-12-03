#!/usr/bin/env python3
"""Write standard input into the workflow run as annotations.

    grep -E '^ *error ' analyze.log | python3 tools/ci/annotate.py --each "Analyzer error"
    tail -50 build.log | python3 tools/ci/annotate.py "Build failed"
    sed -n '9,400p' errors.log | python3 tools/ci/annotate.py --lines 40 "More errors"

Without an option the whole input becomes ONE annotation. `--each` makes every
input line its own annotation; `--lines N` splits the input into annotations
of N lines. A step can carry ten annotations of a kind, so at most nine are
written (the tenth is left for the step's own failure).

The exit status is always 0. Standard library only.
"""

import argparse
import sys

# GitHub keeps 4096 characters of an annotation; stay inside that.
MAX_MESSAGE = 3900
MAX_ANNOTATIONS = 9


def clip(text, limit=MAX_MESSAGE):
    if len(text) <= limit:
        return text
    half = limit // 2
    return text[:half] + "\n... <cut> ...\n" + text[-half:]


def emit(level, title, message):
    message = message.replace("%", "%25").replace("\r", "%0D").replace("\n", "%0A")
    title = title.replace("%", "%25").replace("\r", " ").replace("\n", " ")
    print(f"::{level} title={title}::{clip(message)}")


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("title", help="title of the annotations")
    parser.add_argument("--level", default="error", choices=("error", "warning", "notice"))
    parser.add_argument("--each", action="store_true", help="one annotation per input line")
    parser.add_argument("--lines", type=int, default=0, help="input lines per annotation")
    args = parser.parse_args()

    text = sys.stdin.buffer.read().decode("utf-8", "replace")
    lines = [line.rstrip("\r\n") for line in text.split("\n")]
    if lines and lines[-1] == "":
        lines.pop()

    if args.each:
        groups = [[line] for line in lines if line.strip()]
    elif args.lines > 0:
        groups = [lines[i:i + args.lines] for i in range(0, len(lines), args.lines)]
    else:
        groups = [lines]
    for group in groups[:MAX_ANNOTATIONS]:
        emit(args.level, args.title, "\n".join(group))
    return 0


if __name__ == "__main__":
    sys.exit(main())
