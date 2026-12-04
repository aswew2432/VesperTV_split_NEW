#!/usr/bin/env python3
"""Copy the failed tests of a `flutter test --reporter json` run into the run.

    flutter test --reporter json > test.jsonl 2> test.stderr
    python3 tools/ci/report_tests.py test.jsonl --stderr test.stderr --exit-code $?

A failed run's log lives in the run page, but the downloadable log is not
always reachable from where a run is being watched. This writes the failures
into the run as well, as workflow annotations (a step can carry ten errors;
GitHub keeps at most 4096 characters of each) and into the job summary:

  * one annotation per failed test (the first six): where it is and the
    framework's exception dump (what it expected, what it got, the start of
    its stack trace);
  * one annotation with the names of every failed test;
  * when nothing could be parsed but the run failed: the end of stderr.

The exit status is always 0: the caller keeps the test run's own status.
Standard library only.
"""

import argparse
import json
import os
import re
import sys

# GitHub keeps 4096 characters of an annotation; stay inside that.
MAX_MESSAGE = 3900
MAX_ANNOTATIONS = 9
MAX_DETAILED = 6
STACK_LINES = 18
DUMP_LINES = 40
# Where the framework starts its exception dump in a test's printed output.
DUMP_MARKER = re.compile(
    r"EXCEPTION CAUGHT BY|was thrown running a test|TestFailure|"
    r"^Expected: |overflowed by",
    re.IGNORECASE,
)
MAX_NAMES = 80
SUMMARY_LIMIT = 180000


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


def short(text, limit=110):
    text = " ".join(text.split())
    return text if len(text) <= limit else text[:limit - 1] + "…"


def parse(path):
    """The tests of a JSON reporter stream, in the order they started.

    Each test is a dict with its name, its file, the errors it reported and
    what it printed; `result` is filled in when the test is done. Lines that
    are not JSON events (the tool prints a few) are skipped.

    A failed widget test's details are not in its error event (that one only
    says "Test failed. See exception logs above."): the framework prints its
    exception dump, which arrives as the test's `print` events.
    """
    suites = {}
    tests = {}
    order = []
    with open(path, "rb") as handle:
        for raw in handle:
            try:
                event = json.loads(raw.decode("utf-8", "replace"))
            except ValueError:
                continue
            if not isinstance(event, dict):
                continue
            kind = event.get("type")
            if kind == "suite":
                suite = event.get("suite")
                if isinstance(suite, dict):
                    suites[suite.get("id")] = suite.get("path") or ""
            elif kind == "testStart":
                test = event.get("test")
                if not isinstance(test, dict):
                    continue
                tid = test.get("id")
                if tid is None:
                    continue
                suite_id = test.get("suiteID")
                tests[tid] = {
                    "name": test.get("name") or "",
                    "path": suites.get(suite_id) or test.get("path") or "",
                    "line": test.get("line"),
                    "errors": [],
                    "prints": [],
                    "result": None,
                    "skipped": False,
                }
                order.append(tid)
            elif kind == "print":
                entry = tests.get(event.get("testID"))
                if entry is not None:
                    entry["prints"].append(event.get("message") or "")
            elif kind == "error":
                entry = tests.get(event.get("testID"))
                if entry is not None:
                    entry["errors"].append(
                        (event.get("error") or "", event.get("stackTrace") or "")
                    )
            elif kind == "testDone":
                entry = tests.get(event.get("testID"))
                if entry is not None:
                    entry["result"] = event.get("result")
                    entry["skipped"] = bool(event.get("skipped"))
    return [tests[tid] for tid in order]


def label(test):
    """What a test is called in the annotations: its name, or its file."""
    name = test["name"].strip()
    if name.startswith("loading "):
        # A file that did not compile: "loading test/foo_test.dart".
        return "loading " + os.path.basename(name[len("loading "):])
    return name or relative(test["path"]) or "(unnamed test)"


def dump(test):
    """The framework's exception dump from what a test printed."""
    lines = []
    for message in test["prints"]:
        lines.extend(message.splitlines())
    start = None
    for number, line in enumerate(lines):
        if DUMP_MARKER.search(line):
            start = number
            break
    if start is None:
        start = max(0, len(lines) - DUMP_LINES)
    kept = lines[start:start + DUMP_LINES]
    if start + DUMP_LINES < len(lines):
        kept.append(f"... {len(lines) - start - DUMP_LINES} more printed lines")
    return "\n".join(kept)


def detail(test):
    """A failed test: where it is, its exception dump, then its errors."""
    parts = []
    printed = dump(test)
    if printed:
        parts.append(printed)
    for error, stack in test["errors"]:
        if error.startswith("Test failed. See exception logs above."):
            # The tool's closing summary; the dump above is the detail.
            continue
        lines = [error.rstrip()] if error.strip() else []
        trace = [line for line in stack.splitlines() if line.strip()]
        if trace:
            lines.append("")
            lines.extend(trace[:STACK_LINES])
            if len(trace) > STACK_LINES:
                lines.append(f"... {len(trace) - STACK_LINES} more stack lines")
        parts.append("\n".join(lines))
    if not parts:
        parts.append("(the test failed without an error message)")
    where = relative(test["path"])
    if where and test.get("line"):
        where = f"{where}:{test['line']}"
    if where:
        parts.insert(0, where)
    return "\n".join(parts)


def relative(path):
    """A suite's path from the repository root (the runner's directory)."""
    path = path.replace("\\", "/")
    marker = "/test/"
    if marker in path:
        return "test/" + path.rsplit(marker, 1)[1]
    return path


def tail(path, lines=30):
    if not path or not os.path.isfile(path):
        return ""
    with open(path, "rb") as handle:
        text = handle.read().decode("utf-8", "replace")
    rows = [row.rstrip() for row in text.splitlines() if row.strip()]
    return "\n".join(rows[-lines:])


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("jsonl", help="the output of `flutter test --reporter json`")
    parser.add_argument("--stderr", default="", help="the run's standard error")
    parser.add_argument("--exit-code", default="", help="the run's exit status")
    args = parser.parse_args()

    tests = parse(args.jsonl) if os.path.isfile(args.jsonl) else []
    failed = [
        test
        for test in tests
        if not test["skipped"] and test["result"] in ("failure", "error")
    ]
    passed = sum(
        1 for test in tests if not test["skipped"] and test["result"] == "success"
    )

    # The run page's log: what happened, in a few lines.
    if failed:
        print(f"flutter test: {len(failed)} failed, {passed} passed")
        for test in failed:
            print(f"  FAILED {label(test)}")
            print(detail(test))
            print()
    elif tests:
        print(f"flutter test: {passed} passed")
    else:
        print("flutter test: no test events were reported")

    if failed:
        for test in failed[:MAX_DETAILED]:
            command("error", detail(test), "flutter test: " + short(label(test)))
        names = [label(test) for test in failed]
        listed = names[:MAX_NAMES]
        if len(names) > MAX_NAMES:
            listed.append(f"... and {len(names) - MAX_NAMES} more")
        command(
            "error",
            f"{len(failed)} failed, {passed} passed\n\n" + "\n".join(listed),
            "flutter test: failed tests",
        )
    elif args.exit_code not in ("", "0"):
        # Failed without a failed test: the tool itself (no test events), or
        # something it printed on standard error.
        message = tail(args.stderr) or "flutter test reported no test events."
        command("error", message, f"flutter test failed (exit {args.exit_code})")

    summary = os.environ.get("GITHUB_STEP_SUMMARY")
    if summary and (failed or args.exit_code not in ("", "0")):
        rows = [f"## flutter test: {len(failed)} failed, {passed} passed", ""]
        for test in failed:
            rows.append(f"### {label(test)}")
            rows.append("")
            rows.append("```")
            rows.append(detail(test))
            rows.append("```")
            rows.append("")
        if not failed:
            rows.append("```")
            rows.append(tail(args.stderr) or "flutter test reported no test events.")
            rows.append("```")
        with open(summary, "a", encoding="utf-8") as handle:
            handle.write(clip("\n".join(rows), SUMMARY_LIMIT) + "\n\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())
