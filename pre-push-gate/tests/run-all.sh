#!/usr/bin/env bash
# Run every suite of pre-push-gate in turn, each with the bash that runs this
# script (so `/bin/bash run-all.sh` tests bash 3.2 on macOS). Exit 1 if any
# suite fails; the failing suites are named at the end.
#
# Run: pre-push-gate/tests/run-all.sh

set -u
dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
echo "bash: $BASH ($BASH_VERSION)"
failed=""
for t in "$dir"/*_test.sh; do
  echo
  echo "=== ${t##*/}"
  "$BASH" "$t" || failed="$failed ${t##*/}"
done
echo
if [ -n "$failed" ]; then
  echo "FAILED:$failed" >&2
  exit 1
fi
echo "all suites passed"
