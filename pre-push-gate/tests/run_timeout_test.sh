#!/usr/bin/env bash
# Test suite for lib/run-timeout.sh (run_timeout). Stock macOS has no
# timeout(1). Here a `timeout` and a `gtimeout` that always fail (127) head the
# PATH, so a helper that reached for either would fail: it has to work without
# them.
#
# Run: pre-push-gate/tests/run_timeout_test.sh

set -u
# shellcheck source=lib.sh
. "${BASH_SOURCE[0]%/*}/lib.sh"
# shellcheck source=../lib/run-timeout.sh
. "$REPO/pre-push-gate/lib/run-timeout.sh"

mkdir "$WORK/bin"
for n in timeout gtimeout; do
  printf '#!/bin/sh\necho "%s: command not found" >&2\nexit 127\n' "$n" >"$WORK/bin/$n"
  chmod +x "$WORK/bin/$n"
done
export PATH="$WORK/bin:$PATH"

check "the stub timeout is what a bare call would find" 127 "$(
  timeout 1 true >/dev/null 2>&1
  echo $?
)"

out=$(run_timeout 5 sh -c 'echo hello; exit 0')
check "success: status 0" 0 "$?"
check "success: output passes through" hello "$out"

run_timeout 5 sh -c 'exit 7'
check "the command's own status passes through" 7 "$?"

run_timeout 5 sh -c 'kill -9 $$'
check "a killed command reports 128+signal" 137 "$?"

start=$SECONDS
run_timeout 1 sleep 30
check "timeout: status 124" 124 "$?"
check "timeout: returns promptly" 1 "$((SECONDS - start < 10))"

run_timeout 1 sh -c 'sleep 31 & sleep 32 & wait'
check "timeout with grandchildren: status 124" 124 "$?"
check "timeout: grandchildren killed" "" "$(pgrep -f 'sleep 3[12]$')"

run_timeout 1 sh -c 'trap "" TERM; sleep 33 & wait'
check "a command ignoring TERM is still killed (124)" 124 "$?"
check "no stubborn sleep left" "" "$(pgrep -f 'sleep 33$')"

run_timeout 5 /nonexistent/cmd 2>/dev/null
check "missing command: 127" 127 "$?"

out=$(echo piped | run_timeout 5 cat)
check "stdin passes through" piped "$out"

# A signal to the caller takes the same path as the timeout (143), and the
# whole group goes.
run_timeout 60 sh -c 'sleep 34 & wait' &
rt=$!
sleep 1
pkill -TERM -P "$rt"
wait "$rt"
check "TERM to the supervisor: status 143" 143 "$?"
sleep 0.5
check "TERM to the supervisor: the command is gone" "" "$(pgrep -f 'sleep 34$')"

finish
