#!/usr/bin/env bash
# Test suite for the pre-push-gate options --tools, --setup-hint, --prepare and
# --link, and for lib/check-tools.sh on its own. The gate is run directly with
# the pushed commit named in PRE_COMMIT_TO_REF (what prek sets), in a throwaway
# repository.
#
# Run: pre-push-gate/tests/options_test.sh

set -u
# shellcheck source=lib.sh
. "${BASH_SOURCE[0]%/*}/lib.sh"
CHECK_TOOLS="$REPO/pre-push-gate/lib/check-tools.sh"

mkdir "$WORK/tmp"
export TMPDIR="$WORK/tmp"
leftovers() { find "$TMPDIR" -mindepth 1 -maxdepth 1 | wc -l | tr -d '[:space:]'; }

# --- check-tools.sh on its own ----------------------------------------------
list="$WORK/list"
printf '# a comment\n\nbash 3.2   # trailing comment\ngit\n   sh\n' >"$list"
"$CHECK_TOOLS" "$list" >"$WORK/out" 2>&1
check "check-tools: a good list passes" 0 "$?"
printf 'bash\nno-such-tool-xyz\nalso-missing 1.0\n' >"$list"
"$CHECK_TOOLS" "$list" "make setup" >"$WORK/out" 2>&1
check "check-tools: a missing tool fails" 1 "$?"
check "check-tools: both missing tools are named" 1 "$(grep -c 'missing or outdated: no-such-tool-xyz also-missing' "$WORK/out")"
check "check-tools: the hint is printed" 1 "$(grep -c 'run: make setup' "$WORK/out")"
printf 'bash 99.1\n' >"$list"
"$CHECK_TOOLS" "$list" >"$WORK/out" 2>&1
check "check-tools: an old version fails" 1 "$?"
check "check-tools: the old version is explained" 1 "$(grep -c 'older than the required 99.1' "$WORK/out")"
check "check-tools: without a hint it says install" 1 "$(grep -c 'install them' "$WORK/out")"
printf '*\n' >"$list"
"$CHECK_TOOLS" "$list" >"$WORK/out" 2>&1
check "check-tools: a glob in the list is text, not a pattern" 1 "$?"
"$CHECK_TOOLS" "$WORK/none" >"$WORK/out" 2>&1
check "check-tools: an unreadable list is status 2" 2 "$?"

# --- the repository for the gate runs ---------------------------------------
git init -q -b main "$WORK/w"
cd "$WORK/w" || exit 1
printf '.venv/\nprepared\nlinked/\n' >.gitignore
printf 'bash\ngit # needed for everything\n' >.gate-tools
echo one >f
git add .
git commit -q -m one
head_sha() { git rev-parse HEAD; }
# gate ARG...: run the gate on HEAD; output in $WORK/out, status printed.
gate() {
  PRE_COMMIT_TO_REF=$(head_sha) "$BASH" "$GATE" "$@" </dev/null >"$WORK/out" 2>&1
  echo $?
}
runs="$WORK/runs"
: >"$runs"
count() { wc -l <"$runs" | tr -d '[:space:]'; }
newtree() { echo "$1" >>f && git commit -q -am "$1"; }

# --- --tools: read from the pushed commit -----------------------------------
check "tools: a good list passes" 0 "$(gate --tools .gate-tools --setup-hint 'make setup' -- sh -c "echo run >> '$runs'")"
check "tools: the command ran" 1 "$(count)"

# An uncommitted edit of the list is not what is pushed.
newtree two
printf 'no-such-tool-xyz\n' >.gate-tools
check "tools: an uncommitted bad list is ignored" 0 "$(gate --tools .gate-tools -- sh -c "echo run >> '$runs'")"
check "tools: ... and the command ran" 2 "$(count)"
git checkout -q -- .gate-tools

# A committed bad list blocks BEFORE the command runs, with the hint.
printf 'bash\nno-such-tool-xyz\n' >.gate-tools
git commit -q -am "bad tool list"
check "tools: a missing tool blocks" 1 "$(gate --tools .gate-tools --setup-hint 'make setup' -- sh -c "echo run >> '$runs'")"
check "tools: the command did not run" 2 "$(count)"
check "tools: the tool is named" 1 "$(grep -c 'missing or outdated: no-such-tool-xyz' "$WORK/out")"
check "tools: the hint is shown" 1 "$(grep -c 'run: make setup' "$WORK/out")"
check "tools: the bypass is named" 1 "$(grep -c -- '--no-verify' "$WORK/out")"
check "tools: no temp directory left" 0 "$(leftovers)"
# The working copy is fine, the pushed commit is not: the commit counts.
printf 'bash\n' >.gate-tools
check "tools: the pushed list counts, not the working copy" 1 "$(gate --tools .gate-tools -- sh -c "echo run >> '$runs'")"
git checkout -q -- .gate-tools

printf 'bash 99\n' >.gate-tools
git commit -q -am "old bash"
check "tools: a too old tool blocks" 1 "$(gate --tools .gate-tools -- sh -c "echo run >> '$runs'")"
check "tools: the version is explained" 1 "$(grep -c 'older than the required 99' "$WORK/out")"
git rm -q .gate-tools
git commit -q -m "no list"
check "tools: a list missing from the commit blocks" 1 "$(gate --tools .gate-tools -- sh -c "echo run >> '$runs'")"
check "tools: the missing list is reported" 1 "$(grep -c 'not in the pushed commit' "$WORK/out")"
check "tools: without --tools nothing is checked" 0 "$(gate -- sh -c "echo run >> '$runs'")"
printf 'bash\n' >.gate-tools
git add .gate-tools
git commit -q -m "list back"

# --- several pushed refs, each with its own tool list ------------------------
# Ref lines on stdin, as git sends them to a hook.
gate_refs() { # gate_refs SHA...
  for s in "$@"; do printf 'refs/heads/x %s refs/heads/x 0000000000000000000000000000000000000000\n' "$s"; done |
    "$BASH" "$GATE" --tools .gate-tools -- sh -c "echo run >> '$runs'" >"$WORK/out" 2>&1
  echo $?
}
newtree multi-good
good=$(git rev-parse HEAD)
printf 'bash\nno-such-tool-xyz\n' >.gate-tools
git commit -q -am "multi-bad"
bad=$(git rev-parse HEAD)
printf 'bash\n' >.gate-tools
git commit -q -am "multi-good-again"
b=$(count)
check "multi: a bad list on the second ref blocks" 1 "$(gate_refs "$good" "$bad")"
check "multi: ... the tool is named" 1 "$(grep -c 'no-such-tool-xyz' "$WORK/out")"
check "multi: a bad list on the first ref blocks" 1 "$(gate_refs "$bad" "$good")"
check "multi: nothing ran for the bad ref" 1 "$(( $(count) - b ))"
check "multi: good lists on both refs pass" 0 "$(gate_refs "$good" "$(git rev-parse HEAD)")"

# --- a SHA-256 repository: a deletion's all-zero id is 64 characters --------
if git init -q -b main --object-format=sha256 "$WORK/w256" 2>/dev/null; then
  (
    cd "$WORK/w256" || exit 1
    echo one >f
    git add f
    git commit -q -m one
    z=$(printf '%064d' 0)
    c=$(git rev-parse HEAD)
    printf 'refs/heads/gone %s refs/heads/gone %s\n' "$z" "$c" |
      "$BASH" "$GATE" -- sh -c "echo run >> '$runs'" >"$WORK/out" 2>&1
    echo "$?" >"$WORK/rc-del"
    b=$(count)
    printf 'refs/heads/gone %s refs/heads/gone %s\nrefs/heads/main %s refs/heads/main %s\n' "$z" "$c" "$c" "$z" |
      "$BASH" "$GATE" -- sh -c "echo run >> '$runs'" >"$WORK/out2" 2>&1
    echo "$? $(( $(count) - b ))" >"$WORK/rc-mixed"
  )
  check "sha256: a deletion alone does nothing" 0 "$(cat "$WORK/rc-del")"
  check "sha256: ... and says so" 1 "$(grep -c 'only deletions' "$WORK/out")"
  check "sha256: a deletion next to an update runs the update" "0 1" "$(cat "$WORK/rc-mixed")"
else
  echo "SKIP: this git cannot make a sha256 repository"
fi

# --- the clean-tree check ignores status.showUntrackedFiles ------------------
git config status.showUntrackedFiles no
newtree untracked-config
check "status: a generated file is caught with showUntrackedFiles=no" 1 "$(gate -- sh -c 'echo gen > generated.txt')"
check "status: ... as an unclean tree" 1 "$(grep -c 'not clean' "$WORK/out")"
git config --unset status.showUntrackedFiles

# --- a command that commits its own changes: the pushed tree was not tested --
newtree "head-moved"
check "head: a command that auto-commits a fix blocks" 1 "$(gate -- sh -c 'echo fixed >> f && git commit -q -am autofix')"
check "head: ... the message says HEAD moved" 1 "$(grep -c 'HEAD moved' "$WORK/out")"
check "head: a command that commits an empty change blocks too" 1 "$(gate -- sh -c 'git commit -q --allow-empty -m e')"
check "head: the pushed branch did not move" "main" "$(git rev-parse --abbrev-ref HEAD)"
check "head: a command that checks out the same commit passes" 0 "$(gate -- sh -c 'git checkout -q --detach HEAD')"

# --- a directory that a tool ignores with its own .gitignore -------------------
# By design: pytest's .pytest_cache and venv directories carry a .gitignore with
# `*`, and git status treats them as ignored. A gate that flagged them would
# block every ordinary test run.
newtree "tool-ignored"
check "ignore: a tool's self-ignoring directory is not a change" 0 "$(gate -- sh -c 'mkdir .cache && printf "*\n" > .cache/.gitignore && echo x > .cache/data')"
check "ignore: a plain generated file next to it still blocks" 1 "$(gate -- sh -c 'mkdir .cache && printf "*\n" > .cache/.gitignore && echo x > generated.txt')"

# --- concurrent runs: the state file stays intact -----------------------------
newtree concurrent
pids=""
for i in 1 2 3 4 5 6; do
  PRE_COMMIT_TO_REF=$(head_sha) "$BASH" "$GATE" -- sh -c "sleep 0.$i" </dev/null >"$WORK/out-c$i" 2>&1 &
  pids="$pids $!"
done
rc=0
for p in $pids; do wait "$p" || rc=1; done
st=$(git rev-parse --git-common-dir)/pre-push-gate-passed
check "concurrent: all six runs passed" 0 "$rc"
check "concurrent: every state line is well formed" 0 "$(grep -vcE '^[0-9a-f]{40,64} [0-9a-f]{40,64}$' "$st")"
check "concurrent: no temp file left next to the state" 1 "$(find "$(dirname "$st")" -maxdepth 1 -name 'pre-push-gate-passed*' | wc -l | tr -d '[:space:]')"
check "concurrent: no worktree left" 1 "$(git worktree list | wc -l | tr -d '[:space:]')"

# --- --prepare ---------------------------------------------------------------
newtree three
check "prepare: it runs in the worktree before the command" 0 "$(gate --prepare 'echo ready > prepared' -- sh -c '[ "$(cat prepared)" = ready ]')"
check "prepare: the file it made is gone with the worktree" "" "$(ls prepared 2>/dev/null)"
newtree four
check "prepare: a failing prepare blocks" 1 "$(gate --prepare 'exit 3' -- sh -c "echo run >> '$runs'")"
check "prepare: the command did not run" 5 "$(count)"
check "prepare: the failure is named" 1 "$(grep -c -- '--prepare failed' "$WORK/out")"
check "prepare: a prepare that leaves a tracked-looking file blocks" 1 "$(gate --prepare 'echo x > notignored' -- true)"
check "prepare: ... as an unclean tree" 1 "$(grep -c 'not clean' "$WORK/out")"
newtree five
check "prepare: it is bounded by the timeout" 1 "$(gate --timeout 1 --prepare 'sleep 41' -- true)"
check "prepare: the timeout is reported" 1 "$(grep -c 'timed out after 1s' "$WORK/out")"
check "prepare: nothing left running" "" "$(pgrep -f 'sleep 41$')"
newtree six
check "prepare: nothing is evaluated from the arguments" 0 "$(gate --prepare 'true' -- sh -c 'exit 0' ';touch pwned')"
check "prepare: ... (no file appeared)" "" "$(ls pwned 2>/dev/null)"
check "prepare: no temp directory left" 0 "$(leftovers)"

# --- --link ------------------------------------------------------------------
mkdir -p .venv/bin
echo caller > .venv/marker
newtree seven
check "link: the linked directory is visible in the worktree" 0 "$(gate --link .venv -- sh -c '[ "$(cat .venv/marker)" = caller ] && [ -L .venv ]')"
check "link: the target survives the cleanup" caller "$(cat .venv/marker)"
check "link: no temp directory left" 0 "$(leftovers)"
check "link: git sees no worktree left" 1 "$(git worktree list | wc -l | tr -d '[:space:]')"
newtree eight
check "link: a stray file next to the link still blocks" 1 "$(gate --link .venv -- sh -c 'echo x > stray')"
check "link: ... as an unclean tree" 1 "$(grep -c 'not clean' "$WORK/out")"
check "link: ... and the stray file is not the link" 0 "$(grep -c '\.venv' "$WORK/out")"
newtree nine
check "link: a missing source is skipped with a warning" 0 "$(gate --link nonexistent -- true)"
check "link: ... the warning" 1 "$(grep -c 'nonexistent.*does not exist, skipping' "$WORK/out")"
check "link: a nested path gets its parents" 0 "$(gate --link linked/deep/venv -- true)"
mkdir -p linked/deep/venv
echo nested >linked/deep/venv/m
newtree ten
check "link: a nested link is seen and not counted as a change" 0 "$(gate --link linked/deep/venv -- sh -c '[ "$(cat linked/deep/venv/m)" = nested ]')"
check "link: a path the commit tracks is not linked" 0 "$(gate --link f -- sh -c '[ ! -L f ]')"
check "link: ... with a note" 1 "$(grep -c 'is tracked in the pushed commit' "$WORK/out")"
check "link: the tracked file is untouched" "$(git show HEAD:f)" "$(cat f)"
# A tracked symlink named by --link is not the gate's own: changing it is a change.
ln -s f tracked-link
git add tracked-link
git commit -q -m "tracked symlink"
check "link: a tracked symlink is left alone" 0 "$(gate --link tracked-link -- sh -c '[ "$(readlink tracked-link)" = f ]')"
check "link: a command that rewrites a tracked symlink is not a pass" 1 "$(gate --link tracked-link -- sh -c 'ln -sfn missing tracked-link')"
check "link: ... as an unclean tree" 1 "$(grep -c 'not clean' "$WORK/out")"
check "link: several links" 0 "$(gate --link .venv --link linked/deep/venv -- sh -c '[ -L .venv ] && [ -L linked/deep/venv ]')"

# A pattern without a trailing slash matches the symlink itself; both are fine.
printf '.venv\nprepared\nlinked/\n' >.gitignore
newtree eleven
check "link: .gitignore with a bare .venv pattern" 0 "$(gate --link .venv -- true)"

# The command is part of the state key: the same tree with another --link
# runs again.
count_runs() { echo run >>"$runs"; }
count_runs
b=$(count)
gate --link .venv -- sh -c "echo run >> '$runs'" >/dev/null
gate --link .venv -- sh -c "echo run >> '$runs'" >/dev/null
check "state: the same tree and command skips" "$((b + 1))" "$(count)"
gate -- sh -c "echo run >> '$runs'" >/dev/null
check "state: a different set of links runs again" "$((b + 2))" "$(count)"

finish
