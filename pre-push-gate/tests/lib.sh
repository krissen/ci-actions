# shellcheck shell=bash
# lib.sh -- shared by the suites: scratch directory, hermetic git, check().
# Source it first; it sets REPO (the repository root), GATE (the hook script),
# WORK (a scratch directory removed on exit), pass/fail counters, and the
# `check` and `finish` functions.

# Drop the GIT_DIR etc. a hook caller exports (a suite may itself be run from
# a hook).
# shellcheck source=../lib/clean-git-env.sh
. "${BASH_SOURCE[0]%/*}/../lib/clean-git-env.sh"

REPO=$(cd "${BASH_SOURCE[0]%/*}/../.." && pwd)
# shellcheck disable=SC2034 # used by the suites that source this
GATE="$REPO/pre-push-gate/pre-push-gate.sh"
WORK=$(mktemp -d "$(dirname "${TMPDIR:-/tmp}/.")/pre-push-gate-test.XXXXXX")
trap 'rm -rf "${WORK:?}"' EXIT
trap 'exit 143' INT TERM HUP

# Global and system git config are ignored; every commit has an identity.
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid
export GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid

pass=0
fail=0
check() { # check <label> <expected> <actual>
  if [ "$2" = "$3" ]; then
    echo "PASS: $1"
    pass=$((pass + 1))
  else
    echo "FAIL: $1 (expected '$2', got '$3')" >&2
    fail=$((fail + 1))
  fi
}

finish() {
  echo
  echo "== $pass passed, $fail failed =="
  [ "$fail" -eq 0 ]
}
