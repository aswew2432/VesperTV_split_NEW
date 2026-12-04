#!/usr/bin/env python3
"""Copy the failed tests of a `flutter test --reporter json` run into the run.

    flutter test --reporter json > test.jsonl 2> test.stderr
    python3 tools/ci/report_tests.py test.jsonl --stderr test.stderr --exit-code $?

A failed run's log lives in the run page, but the downloadable log is not
always reachable from where a run is being watched. This writes the failures
into the run as well, as workflow annotations (a step can carry ten errors;
GitHub keeps at most 4096 characters of each) and into the job summary:

  * one annotation per failed test (the first six): what it expected and
    what it got, then the first lines of its stack trace;
  * one annotation with the names of every failed test;
  * when nothing could be parsed but the run failed: the end of stderr.

The exit status is always 0: the caller keeps the test run's own status.
Standard library only.
"""

import argparse
import json
import os
import sys

# GitHub keeps 4096 characters of an annotation; stay inside that.
MAX_MESSAGE = 3900
MAX_ANNOTATIONS = 9
MAX_DETAILED = 6
STACK_LINES = 18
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

    Each test is a dict with its name, its file and the errors it reported;
    `result` is filled in when the test is done. Lines that are not JSON
    events (the tool prints a few) are skipped.
    """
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
            if kind == "testStart":
                test = event.get("test")
                if not isinstance(test, dict):
                    continue
                tid = test.get("id")
                if tid is None:
                    continue
                tests[tid] = {
                    "name": test.get("name") or "",
                    "path": test.get("path") or "",
                    "line": test.get("line"),
                    "errors": [],
                    "result": None,
                    "skipped": False,
                }
                order.append(tid)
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
    return name or test["path"] or "(unnamed test)"


def detail(test):
    """A failed test's errors: each with the start of its stack trace."""
    parts = []
    for error, stack in test["errors"]:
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
    where = test["path"]
    if where and test.get("line"):
        where = f"{where}:{test['line']}"
    if where:
        parts.insert(0, where)
    return "\n".join(parts)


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
