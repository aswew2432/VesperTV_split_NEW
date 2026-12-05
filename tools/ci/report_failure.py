#!/usr/bin/env python3
"""Copy the useful part of a failed build log into the workflow run itself.

A failed build's log lives in the run page, but the downloadable log is not
always reachable from where a build is being watched. This writes the failure
into the run as well, as workflow annotations (a step can carry ten errors;
GitHub keeps at most 4096 characters of each):

  * the first and the last distinct error lines of the log;
  * the `Caused by:` chain, which is where Gradle puts the real reason;
  * the lines around the last "what went wrong" marker;
  * the end of the log.

The end of the log also goes into the job summary. The exit status is always
0: the caller keeps the build's own status.

    python3 tools/ci/report_failure.py --log build.log --title "Android build"

Standard library only; runs on the Linux, macOS and Windows runners.
"""

import argparse
import os
import re
import sys

# Colour codes and cursor moves of Gradle, Ninja, Flutter, xcodebuild.
ANSI = re.compile(r"\x1b\[[0-9;?]*[ -/]*[@-~]|\x1b\][^\x07]*(?:\x07|\x1b\\)")

# An error line, as the tools print it. Deliberately narrow: a verbose build
# log is full of harmless lines that merely contain words like "missing" or
# "could not", and those would push the real errors out of the annotations.
ERROR_LINE = re.compile(
    r"^ERROR: |"                              # Flutter's kernel compile
    r"^\s*error • |"                          # the analyzer
    r"\berror GC[0-9A-F]+:|"                  # MSVC (flutter assemble)
    r":\d+: error:|"                          # javac, clang, Xcode, CFE
    r"^e: .*error|"                           # Kotlin
    r"^FAILED: |"                             # ninja
    r"^CMake Error|"
    r"\*\* BUILD FAILED|"
    r"^Error: |"                              # the flutter tool, pub
    r"^Exception:|"
    r"^Caused by:|"
    r"\* What went wrong:|"
    r"^FAILURE: |"
    r"BUILD FAILED|"
    r"> Task .* FAILED|"
    r"Execution failed for task|"
    r"finished with non-zero exit value|"
    r"Unhandled exception|"
    r"version solving failed|"
    r"Failed to update packages|"
    r"\[ERROR\]|"
    r"^error: |"
    r" error: ",
    re.IGNORECASE,
)

# Where a tool announces the failure; the lines around the last one say what
# went wrong.
FAILURE_MARKER = re.compile(
    r"\* What went wrong:|FAILURE: Build failed|BUILD FAILED|^FAILED: |"
    r"\*\* BUILD FAILED|Unhandled exception|^Target .* failed|"
    r"^Command .* failed|^Error: |version solving failed|"
    r"Failed to update packages",
    re.IGNORECASE,
)

CAUSED_BY = re.compile(r"Caused by:")

# Every distinct error line, as warnings (a step keeps ten errors only), in
# pieces that fit an annotation: a Dart compile against an older SDK fails
# with dozens of lines, and the log file is not always downloadable where
# the run is watched.
MAX_ALL_ERRORS = 9
ALL_ERRORS_PIECE = 3700

# GitHub keeps 4096 characters of an annotation; stay inside that.
MAX_MESSAGE = 3900
LINE_ERRORS_EACH_END = 3
MAX_CAUSED_BY = 8


def read_lines(path):
    """The log's lines without colour codes or progress redraws."""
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
        lines = []
        for raw in raw_lines:
            line = ANSI.sub("", decode(raw)).rstrip("\r\n")
            # A progress bar redraws itself with \r: keep its last state.
            lines.append(line.split("\r")[-1].rstrip())
        return lines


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
    print(f"::{kind} title={title}::{clip(message)}")


def numbered(lines):
    return "\n".join(f"{number}: {line}" for number, line in lines)


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--log", required=True, help="the build's log file")
    parser.add_argument("--title", required=True, help="name of the build")
    parser.add_argument("--exit-code", default="", help="the build's exit status")
    parser.add_argument("--before", type=int, default=40,
                        help="lines kept before the failure marker")
    parser.add_argument("--after", type=int, default=25,
                        help="lines kept after the failure marker")
    parser.add_argument("--tail", type=int, default=25,
                        help="lines kept from the end of the log")
    args = parser.parse_args()

    title = f"{args.title} failed"
    if args.exit_code:
        title += f" (exit {args.exit_code})"

    if not os.path.isfile(args.log):
        command("error", f"{args.log} was not written, so there is no log to show",
                title)
        return 0
    lines = read_lines(args.log)
    if not lines:
        command("error", f"{args.log} is empty: the build printed nothing", title)
        return 0

    # The distinct error lines: the root cause of a compile error is at the
    # top of the log, the final failure at its bottom.
    hits = []
    seen = set()
    for number, line in enumerate(lines, 1):
        if ERROR_LINE.search(line):
            key = line.strip()
            if key not in seen:
                seen.add(key)
                hits.append((number, line.strip()))
    first = hits[:LINE_ERRORS_EACH_END]
    last = hits[-LINE_ERRORS_EACH_END:] if len(hits) > LINE_ERRORS_EACH_END else []
    for number, line in first:
        command("error", f"line {number}: {line}", title + " - first errors")
    for number, line in last:
        command("error", f"line {number}: {line}", title + " - last errors")
    if len(hits) > 2 * LINE_ERRORS_EACH_END:
        text = numbered(hits)
        pieces = [text[i:i + ALL_ERRORS_PIECE]
                  for i in range(0, len(text), ALL_ERRORS_PIECE)]
        for index, piece in enumerate(pieces[:MAX_ALL_ERRORS], 1):
            command("warning", piece,
                    title + f" - all {len(hits)} error lines "
                            f"({index}/{min(len(pieces), MAX_ALL_ERRORS)})")

    # Gradle's reason: the `Caused by:` chain, last ones first.
    causes = []
    seen = set()
    for number, line in enumerate(lines, 1):
        if CAUSED_BY.search(line):
            key = line.strip()
            if key not in seen:
                seen.add(key)
                causes.append((number, line.strip()))
    if causes:
        command("error", numbered(causes[-MAX_CAUSED_BY:][::-1]),
                title + " - caused by")

    # The lines around the last "what went wrong".
    marker = None
    for number, line in enumerate(lines):
        if FAILURE_MARKER.search(line):
            marker = number
    if marker is not None:
        start = max(0, marker - args.before)
        end = min(len(lines), marker + args.after + 1)
        command("error", numbered([(n + 1, l) for n, l in
                                   enumerate(lines[start:end], start)]),
                title + f" - lines {start + 1}-{end}")

    # The end of the log, unless the window above already reaches it.
    if marker is None or marker + args.after + 1 < len(lines):
        tail = lines[-args.tail:]
        command("error", numbered([(n + 1, l) for n, l in
                                   enumerate(tail, len(lines) - len(tail))]),
                title + f" - last {len(tail)} lines")

    summary = os.environ.get("GITHUB_STEP_SUMMARY")
    if summary:
        with open(summary, "a", encoding="utf-8") as handle:
            handle.write(f"## {title}\n\n````\n{clip(chr(10).join(lines[-200:]))}\n````\n\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())
