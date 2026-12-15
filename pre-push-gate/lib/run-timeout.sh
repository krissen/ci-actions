# shellcheck shell=bash
# run-timeout.sh -- source this for run_timeout SECONDS COMMAND [ARG...].
#
# A portable stand-in for timeout(1), which stock macOS lacks (GNU coreutils
# ships it, as `gtimeout` under Homebrew's default names). Python 3 is already
# a dependency of the suites (mutate.sh). The command runs in its own session;
# after SECONDS the whole group is killed (TERM, 2 s grace, KILL) and the
# status is 124, as with timeout(1). INT, TERM and HUP to the caller take the
# same path (143), so nothing is left running. Otherwise the status is the
# command's own. stdin, stdout and stderr pass through.

_run_timeout_py=$(
  cat <<'PY'
import os
import signal
import subprocess
import sys
import time

secs = float(sys.argv[1])
cmd = sys.argv[2:]
cancelled = []
for sig in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
    signal.signal(sig, lambda s, f: cancelled.append(s))


def kill_group(p, sig):
    try:
        os.killpg(p.pid, sig)
    except (ProcessLookupError, PermissionError):
        pass


try:
    p = subprocess.Popen(cmd, start_new_session=True)
except OSError as e:
    print(f"run_timeout: {cmd[0]}: {e.strerror}", file=sys.stderr)
    sys.exit(127 if isinstance(e, FileNotFoundError) else 126)
deadline = time.monotonic() + secs
rc = None
while rc is None and not cancelled and time.monotonic() < deadline:
    try:
        rc = p.wait(timeout=0.1)
    except subprocess.TimeoutExpired:
        pass
if rc is not None:
    kill_group(p, signal.SIGKILL)  # leftovers of the finished command
    sys.exit(rc if rc >= 0 else 128 - rc)
kill_group(p, signal.SIGTERM)
try:
    p.wait(timeout=2)
except subprocess.TimeoutExpired:
    pass
kill_group(p, signal.SIGKILL)
p.wait()
sys.exit(143 if cancelled else 124)
PY
)

# The program travels as an argument (python3 -c), so stdin stays the command's.
run_timeout() {
  python3 -I -c "$_run_timeout_py" "$@"
}
