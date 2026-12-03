#!/usr/bin/env bash
# Run a build command, keep its whole output in a log file and, when the
# command fails, copy the useful part of that log into the run's annotations
# and job summary (tools/ci/report_failure.py).
#
#   tools/ci/run_logged.sh [-q] <log-file> <title> <command> [args...]
#
#   -q  keep the output in the log file only. For verbose builds (-v), whose
#       log is far too long to stream into the run page: the end of the log
#       is printed when the command succeeds or fails, and the file goes on
#       the build-*-log artifact.
#
# The exit status is the command's own, so a step that uses this fails exactly
# when the build does.
set -uo pipefail

quiet=0
if [ "${1:-}" = "-q" ]; then
  quiet=1
  shift
fi
if [ "$#" -lt 3 ]; then
  echo "usage: ${BASH_SOURCE[0]} [-q] <log-file> <title> <command> [args...]" >&2
  exit 2
fi

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
log="$1"
title="$2"
shift 2

if [ "$quiet" -eq 1 ]; then
  "$@" >"$log" 2>&1
  code=$?
else
  "$@" 2>&1 | tee "$log"
  code="${PIPESTATUS[0]}"
fi

if [ "$code" -ne 0 ]; then
  python3 "$here/report_failure.py" --log "$log" --title "$title" --exit-code "$code"
  if [ "$quiet" -eq 1 ]; then
    echo "::group::Last 200 lines of $log"
    tail -200 "$log"
    echo "::endgroup::"
  fi
else
  if [ "$quiet" -eq 1 ]; then
    tail -20 "$log"
  else
    grep -E "Built build/|app-arm|app-x86|Xcode build done" "$log" | head || true
  fi
fi

exit "$code"
