#!/usr/bin/env python3
"""Copy the useful part of a failed build log into the workflow run itself.

A failed build's log lives in the run page, but the downloadable log is not
always reachable from where a build is being watched. This writes the failure
into the run as well:

  * workflow annotations (a step can carry ten errors): the first distinct
    error lines of the log, the lines around the first one, and the end of
    the log;
  * the job summary, with the end of the log.

The exit status is always 0: the caller keeps the build's own status.

    python3 tools/ci/report_failure.py --log build.log --title "Android build"

Standard library only; runs on the Linux, macOS and Windows runners.
"""

import argparse
import collections
import os
import re
import sys

# Colour codes and cursor moves of Gradle, Ninja, Flutter, xcodebuild.
ANSI = re.compile(r"\x1b\[[0-9;?]*[ -/]*[@-~]|\x1b\][^\x07]*(?:\x07|\x1b\\)")

# What a failed build says, whatever the tool: Dart, Gradle, Ninja/CMake,
# pub, Xcode, the webOS CLI.
ERROR_LINE = re.compile(
    r"error|exception|fail|undefined|unresolved|could not|cannot|can't|"
    r"no such|not found|not supported|unsupported|missing|invalid|denied|"
    r"refused|timed out|timeout|what went wrong",
    re.IGNORECASE,
)

# The runner accepts 64 KB per annotation; stay well inside it.
MAX_MESSAGE = 30000
MAX_ERROR_LINES = 8


def read_lines(path):
    """Yields the log's lines without colour codes or progress redraws."""
    with open(path, "rb") as handle:
        head = handle.read(2)
        handle.seek(0)
        if head in (b"\xff\xfe", b"\xfe\xff"):
            # Windows PowerShell's Tee-Object writes UTF-16.
            text = handle.read().decode("utf-16", "replace")
            raw_lines = text.split("\n")
            decode = lambda raw: raw
        else:
            raw_lines = handle
            decode = lambda raw: raw.decode("utf-8", "replace")
        for raw in raw_lines:
            line = ANSI.sub("", decode(raw)).rstrip("\r\n")
            # A progress bar redraws itself with \r: keep its last state.
            yield line.split("\r")[-1].rstrip()


def clip(text, limit=MAX_MESSAGE):
    """Keeps the head and the tail of a text that is too long."""
    if len(text) <= limit:
        return text
    half = limit // 2
    return text[:half] + "\n... <cut> ...\n" + text[-half:]


def command(kind, message, title):
    """Prints one workflow command; newlines in the message need escaping."""
    message = message.replace("%", "%25").replace("\r", "%0D").replace("\n", "%0A")
    title = title.replace("%", "%25").replace("\r", " ").replace("\n", " ")
    print(f"::{kind} title={title}::{message}")


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--log", required=True, help="the build's log file")
    parser.add_argument("--title", required=True, help="name of the build")
    parser.add_argument("--exit-code", default="", help="the build's exit status")
    parser.add_argument("--context", type=int, default=15,
                        help="lines kept before the first error line")
    parser.add_argument("--after", type=int, default=40,
                        help="lines kept after the first error line")
    parser.add_argument("--tail", type=int, default=80,
                        help="lines kept from the end of the log")
    args = parser.parse_args()

    if not os.path.isfile(args.log):
        command("error", f"{args.log} was not written, so there is no log to show",
                f"{args.title} failed")
        return 0

    before = collections.deque(maxlen=max(args.context, 0))
    tail = collections.deque(maxlen=max(args.tail, 1))
    errors = []            # (line number, text), distinct texts, in order
    seen = set()
    context = []           # the lines around the first error
    after_left = 0
    total = 0

    for number, line in enumerate(read_lines(args.log), 1):
        total = number
        tail.append(line)
        if context and after_left > 0:
            context.append(line)
            after_left -= 1
        elif not context and ERROR_LINE.search(line):
            context = list(before) + [line]
            after_left = max(args.after, 0)
        before.append(line)
        if len(errors) < MAX_ERROR_LINES and ERROR_LINE.search(line):
            key = line.strip()
            if key and key not in seen:
                seen.add(key)
                errors.append((number, line))

    title = f"{args.title} failed"
    if args.exit_code:
        title += f" (exit {args.exit_code})"

    if total == 0:
        command("error", f"{args.log} is empty: the build printed nothing", title)
        return 0

    # 1. The first distinct error lines: the root cause of a compile error is
    #    at the top of the log, not at its end.
    for number, line in errors:
        command("error", clip(f"line {number}: {line.strip()}", 2000), title)

    # 2. The lines around the first error line.
    if context:
        command("error", clip("\n".join(context)), title + " - first error")

    # 3. The end of the log: what the tool itself says went wrong.
    tail_text = "\n".join(tail)
    command("error", clip(tail_text), title + f" - last {len(tail)} lines")

    summary = os.environ.get("GITHUB_STEP_SUMMARY")
    if summary:
        with open(summary, "a", encoding="utf-8") as handle:
            handle.write(f"## {title}\n\n````\n{clip(tail_text)}\n````\n\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())
