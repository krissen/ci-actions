#!/usr/bin/env bash
# Test suite for pre-push-gate.sh. Real pushes from a throwaway repo to a local
# bare remote, with the gate installed as the repo's pre-push hook and a stub
# command in place of the real suites, so the suite stays fast. The hook runs
# the gate with the same bash as this suite ($BASH), so `/bin/bash gate_test.sh`
# exercises bash 3.2 on macOS.
#
# Run: pre-push-gate/tests/gate_test.sh

set -u
# shellcheck source=lib.sh
. "${BASH_SOURCE[0]%/*}/lib.sh"

runs="$WORK/runs"
failflag="$WORK/fail"
export GATE_STUB="echo run >> '$runs'; [ ! -e '$failflag' ]"
export GATE_OPTS=""

git init -q --bare "$WORK/remote.git"
git init -q -b main "$WORK/w"
cd "$WORK/w" || exit 1
git remote add origin "$WORK/remote.git"
mkdir -p .git/hooks
cat >.git/hooks/pre-push <<HOOK
#!/bin/sh
# GATE_OPTS is word-split on purpose; GATE_STUB is one argument.
exec "$BASH" "$GATE" \$GATE_OPTS -- bash -c "\$GATE_STUB"
HOOK
chmod +x .git/hooks/pre-push
echo one >f
git add f
git commit -q -m one

state=.git/pre-push-gate-passed
count() { [ -f "$runs" ] && wc -l <"$runs" | tr -d '[:space:]' || echo 0; }
push() {
  git push -q "$@" >"$WORK/out" 2>&1
  echo $?
}
tree_of() { git rev-parse "$1^{tree}"; }
recorded() { grep -c "^$(tree_of "$1") " "$state" 2>/dev/null || true; }

check "passing push succeeds" 0 "$(push origin main)"
check "passing push ran the check once" 1 "$(count)"
check "passing push recorded the tree" 1 "$(recorded HEAD)"

# Same tree, new commit (empty commit = rebase without content change).
git commit -q --allow-empty -m same-tree
check "same tree pushes" 0 "$(push origin main)"
check "same tree skips the check" 1 "$(count)"
grep -q "skipping" "$WORK/out"
check "skip is announced" 0 "$?"

# The state is keyed on the command too: another command is not a pass.
first_stub=$GATE_STUB
git commit -q --allow-empty -m same-tree-2
GATE_STUB="echo run >> '$runs'; true # changed command"
check "changed command: push passes" 0 "$(push origin main)"
check "changed command on a passed tree runs again" 2 "$(count)"
check "both commands are recorded for the tree" 2 "$(recorded HEAD)"
GATE_STUB=$first_stub
git commit -q --allow-empty -m same-tree-3
check "the first command still skips" 0 "$(push origin main)"
check "the first command did not run again" 2 "$(count)"

# Changed tree, failing check blocks and does not record.
echo two >>f
git commit -q -am two
touch "$failflag"
remote_before=$(git --git-dir="$WORK/remote.git" rev-parse main)
check "failing check blocks the push" 1 "$(push origin main)"
check "failing check ran" 3 "$(count)"
grep -q -- "--no-verify" "$WORK/out"
check "block names the bypass" 0 "$?"
check "remote did not move" "$remote_before" "$(git --git-dir="$WORK/remote.git" rev-parse main)"
check "failure records nothing for the new tree" 0 "$(recorded HEAD)"
rm "$failflag"
check "fixed check lets the push through" 0 "$(push origin main)"
check "fixed check ran again" 4 "$(count)"

# Branch deletion does nothing, even with a failing check.
git branch side
check "side branch push passes (same tree)" 0 "$(push origin side)"
touch "$failflag"
before=$(count)
check "branch deletion passes" 0 "$(push origin --delete side)"
check "branch deletion runs nothing" "$before" "$(count)"
rm "$failflag"

# The check runs on the PUSHED commit in a throwaway worktree, not on the
# working tree. Everything below logs what the check saw.
mkdir "$WORK/tmp"
export TMPDIR="$WORK/tmp"
seen="$WORK/seen"
export GATE_STUB="echo run >> '$runs'; { pwd; git rev-parse HEAD; cat f; ls; } >> '$seen'; [ ! -e '$failflag' ]"
wtlist() { git worktree list | wc -l | tr -d '[:space:]'; }
leftovers() { find "$TMPDIR" -mindepth 1 -maxdepth 1 | wc -l | tr -d '[:space:]'; }
wt_before=$(wtlist)

# Uncommitted edits to a tracked file do not matter: the commit is tested.
echo three >>f
git commit -q -am three
echo dirt >>f
: >"$seen"
check "dirty worktree: push passes" 0 "$(push origin main)"
check "dirty worktree: the check saw the commit, not the edit" 0 "$(grep -c dirt "$seen")"
check "dirty worktree: the check ran in a throwaway worktree" 0 "$(grep -c "^$WORK/w\$" "$seen")"
check "dirty worktree: the check ran on the pushed commit" 1 "$(grep -c "^$(git rev-parse HEAD)\$" "$seen")"
check "dirty worktree: no worktree or temp directory left" "$wt_before/0" "$(wtlist)/$(leftovers)"
git checkout -q -- f

# An untracked file the check needs is not in the pushed tree: blocked.
echo four >>f
git commit -q -am four
echo lib >newlib
export GATE_STUB="echo run >> '$runs'; [ -e newlib ]"
check "untracked input: push blocked" 1 "$(push origin main)"
grep -q "failed (status" "$WORK/out"
check "untracked input: the failure is reported" 0 "$?"
check "untracked input: no worktree or temp directory left" "$wt_before/0" "$(wtlist)/$(leftovers)"
check "untracked input: the tree was not recorded" 0 "$(recorded HEAD)"
git add newlib
git commit -q -m newlib
check "the same input committed: push passes" 0 "$(push origin main)"

# A pushed commit other than HEAD is the one tested.
git checkout -q -b other
echo other >>f
git commit -q -am other
other_sha=$(git rev-parse HEAD)
git checkout -q main
export GATE_STUB="echo run >> '$runs'; { pwd; git rev-parse HEAD; cat f; } >> '$seen'; [ ! -e '$failflag' ]"
: >"$seen"
check "non-HEAD sha: push passes" 0 "$(push origin other)"
check "non-HEAD sha: the check ran on that commit" 1 "$(grep -c "^$other_sha\$" "$seen")"
check "non-HEAD sha: not on HEAD" 0 "$(grep -c "^$(git rev-parse main)\$" "$seen")"
check "non-HEAD sha: the pushed tree is recorded" 1 "$(recorded other)"

# A failing check leaves nothing behind either.
touch "$failflag"
git checkout -q other
echo more >>f
git commit -q -am more
check "failing check blocks" 1 "$(push origin other)"
check "failing check: no worktree or temp directory left" "$wt_before/0" "$(wtlist)/$(leftovers)"
rm "$failflag"
git checkout -q main

# A check that rewrites tracked files, or leaves a new file, is not a pass.
export GATE_STUB="echo run >> '$runs'; echo fixed >> f"
before=$(count)
echo five >>f
git commit -q -am five
check "autofixing check blocks" 1 "$(push origin main)"
check "autofixing check ran" "$((before + 1))" "$(count)"
check "autofix: the message says the tree was not clean" 1 "$(grep -c "not clean" "$WORK/out")"
check "autofix: the main checkout is untouched" "" "$(git status --porcelain)"
check "autofix: no worktree or temp directory left" "$wt_before/0" "$(wtlist)/$(leftovers)"
export GATE_STUB="echo run >> '$runs'; echo gen > generated.txt"
check "a check that leaves a new file blocks" 1 "$(push origin main)"
check "generated file: no worktree or temp directory left" "$wt_before/0" "$(wtlist)/$(leftovers)"

# An interrupted run removes its worktree and kills the check.
export GATE_STUB="echo started >> '$WORK/started'; exec sleep 37"
rm -f "$WORK/started"
PRE_COMMIT_TO_REF=$(git rev-parse main) "$BASH" "$GATE" -- bash -c "$GATE_STUB" </dev/null >"$WORK/out" 2>&1 &
pp=$!
for _ in $(seq 1 50); do
  [ -s "$WORK/started" ] && break
  sleep 0.2
done
check "interrupt: a worktree exists while the check runs" "$((wt_before + 1))" "$(wtlist)"
kill -TERM "$pp"
wait "$pp"
check "interrupt: exit status 143" 143 "$?"
check "interrupt: worktree removed" "$wt_before" "$(wtlist)"
check "interrupt: temp directory removed" 0 "$(leftovers)"
check "interrupt: the check was killed" "" "$(pgrep -f 'sleep 37$')"

# The gate touches only its own worktree registration: another worktree of the
# clone whose directory is gone (an unmounted volume, a renamed directory) must
# survive a run that passes, one that fails and one that is interrupted.
git worktree add -q "$WORK/other" -b other-wt
mv "$WORK/other" "$WORK/other-unplugged"
other_reg() { find .git/worktrees -mindepth 1 -maxdepth 1 -name 'other*' | wc -l | tr -d '[:space:]'; }
check "control: the unplugged worktree is registered and prunable" "1/1" "$(other_reg)/$(git worktree list --porcelain | grep -c '^prunable')"
export GATE_STUB="echo run >> '$runs'; [ ! -e '$failflag' ]"
echo unplugged1 >>f
git commit -q -am unplugged1
check "unplugged worktree: a passing run" 0 "$(push origin main)"
check "unplugged worktree: ... leaves its registration" 1 "$(other_reg)"
echo unplugged2 >>f
git commit -q -am unplugged2
touch "$failflag"
check "unplugged worktree: a failing run" 1 "$(push origin main)"
check "unplugged worktree: ... leaves its registration" 1 "$(other_reg)"
rm "$failflag"
export GATE_STUB="echo started >> '$WORK/started2'; exec sleep 36"
rm -f "$WORK/started2"
PRE_COMMIT_TO_REF=$(git rev-parse main) "$BASH" "$GATE" -- bash -c "$GATE_STUB" </dev/null >"$WORK/out" 2>&1 &
pp=$!
for _ in $(seq 1 50); do
  [ -s "$WORK/started2" ] && break
  sleep 0.2
done
kill -TERM "$pp"
wait "$pp"
check "unplugged worktree: an interrupted run exits 143" 143 "$?"
check "unplugged worktree: ... leaves its registration" 1 "$(other_reg)"
check "unplugged worktree: ... and the gate's own is gone (only the unplugged one is left)" "$((wt_before + 1))" "$(wtlist)"
git worktree remove --force "$WORK/other-unplugged" 2>/dev/null
git worktree prune
git branch -q -D other-wt
export GATE_STUB="echo run >> '$runs'; [ ! -e '$failflag' ]"

# The timeout kills the whole process group and blocks the push.
export GATE_STUB="sleep 38 & sleep 39 & wait"
GATE_OPTS="--timeout 1"
start=$SECONDS
check "timeout: the push is blocked" 1 "$(push origin main)"
check "timeout: it returns promptly" 1 "$((SECONDS - start < 15))"
check "timeout: the message says so" 1 "$(grep -c "timed out after 1s" "$WORK/out")"
check "timeout: nothing left running" "" "$(pgrep -f 'sleep 3[89]$')"
check "timeout: no worktree or temp directory left" "$wt_before/0" "$(wtlist)/$(leftovers)"
GATE_OPTS=""

# Several refs in one push, through the plain git hook: every ref is tested, and
# a failing second ref blocks the whole push (git sends all ref lines on stdin).
git checkout -q main
git branch -q m1
git checkout -q -b m2
echo m2 >>f
git commit -q -am m2
git checkout -q main
echo m1 >>f
git commit -q -am m1
git branch -q -f m1
git checkout -q m2
m2_sha=$(git rev-parse m2)
export GATE_STUB="echo run \$(git rev-parse HEAD) >> '$runs'; [ \"\$(git rev-parse HEAD)\" != \"$m2_sha\" ]"
before=$(count)
check "multi-ref: a failing second ref blocks the push" 1 "$(push origin m1 m2)"
check "multi-ref: both refs were tested" 2 "$(( $(count) - before ))"
check "multi-ref: nothing reached the remote" 0 "$(git --git-dir="$WORK/remote.git" branch --list 'm[12]' | wc -l | tr -d '[:space:]')"
git checkout -q main

# A worktree shares the state under the common git dir.
export GATE_STUB="echo run >> '$runs'; [ ! -e '$failflag' ]"
git worktree add -q "$WORK/wt" -b wtbranch
check "check passes in main work tree" 0 "$(push origin main)"
before=$(count)
(cd "$WORK/wt" && git push -q origin wtbranch >"$WORK/out" 2>&1)
check "worktree with the same tree skips" "$before" "$(count)"

# The check runs with a clean git environment: a hook's GIT_DIR must not send
# the suites' git calls to the pushed repository. The check does what suites do
# (init, config, commit, remote in a temp dir). Without the clean environment
# this rewrites the repo named by GIT_DIR.
snap() { {
  git for-each-ref refs/heads refs/tags
  git symbolic-ref -q HEAD
  cat .git/config
  git rev-parse HEAD
  git status --porcelain
} 2>&1; }
git checkout -q -b leak
echo leak >>f
git commit -q -am leak
before_snap=$(snap)
export GATE_STUB="d=\$(mktemp -d); cd \"\$d\" && git init -q && git config user.name junk && git config user.email j@x && git remote add github https://example.invalid/x && git commit -q --allow-empty -m junk; rc=\$?; cd /; rm -rf \"\$d\"; exit \$rc"
GIT_DIR="$PWD/.git" GIT_INDEX_FILE="$PWD/.git/index" git push -q origin leak >"$WORK/out" 2>&1
leak_rc=$?
[ "$leak_rc" -eq 0 ] || cat "$WORK/out" >&2
check "leaky check passes" 0 "$leak_rc"
check "GIT_DIR from the hook does not reach the check's git calls" "$before_snap" "$(snap)"

# No PRE_COMMIT_* variable reaches the check (a nested prek would act on it);
# the helper directory is exported for the command to source.
git checkout -q -b envs
echo envs >>f
git commit -q -am envs
head_sha=$(git rev-parse HEAD)
export GATE_STUB="env | grep -c '^PRE_COMMIT_' > '$WORK/precommit-count'; echo \"\$PRE_PUSH_GATE_LIB\" > '$WORK/libdir'; [ \"\$PRE_PUSH_GATE_COMMIT\" = \"$head_sha\" ]"
check "env: push passes" 0 "$(
  export PRE_COMMIT_REMOTE_NAME=origin PRE_COMMIT_FROM_REF=abc
  push origin envs
)"
check "env: the push's PRE_COMMIT_* variables are not passed on" 0 "$(cat "$WORK/precommit-count")"
check "env: PRE_PUSH_GATE_LIB names the helper directory" "$REPO/pre-push-gate/lib" "$(cat "$WORK/libdir")"
check "env: the helpers are there" 2 "$(find "$(cat "$WORK/libdir")" -name clean-git-env.sh -o -name run-timeout.sh | wc -l | tr -d '[:space:]')"

# Arguments are argv, never eval: spaces, quotes, ; and $() reach the command
# as they are and nothing is run from them.
cd "$WORK/w" || exit 1
git checkout -q main
echo argv >>f
git commit -q -am argv
args="$WORK/args"
rm -f "$args" "$WORK/pwned"
PRE_COMMIT_TO_REF=$(git rev-parse HEAD) "$BASH" "$GATE" -- bash -c 'printf "<%s>" "$@" > "$0"' "$args" 'a b' ';touch pwned' '$(touch pwned)' "it's" </dev/null >"$WORK/out" 2>&1
check "argv: the command passes" 0 "$?"
check "argv: the arguments arrive as given" "<a b><;touch pwned><\$(touch pwned)><it's>" "$(cat "$args")"
check "argv: nothing was evaluated" "" "$(ls "$WORK/pwned" pwned 2>/dev/null)"

# Usage errors exit 2 and name the problem.
gate_rc() { # gate_rc ARG... : run the gate with these arguments, print its status
  PRE_COMMIT_TO_REF=$(git rev-parse HEAD) "$BASH" "$GATE" "$@" </dev/null >"$WORK/out" 2>&1
  echo $?
}
check "usage: no command" 2 "$(gate_rc --timeout 5)"
check "usage: unknown argument" 2 "$(gate_rc --nope -- true)"
check "usage: the command needs the --" 2 "$(gate_rc true)"
check "usage: a value is missing" 2 "$(gate_rc --tools)"
check "usage: a bad timeout" 2 "$(gate_rc --timeout soon -- true)"
check "usage: a zero timeout" 2 "$(gate_rc --timeout 0 -- true)"
check "usage: --link outside the repository" 2 "$(gate_rc --link ../x -- true)"
check "usage: --link inside .git" 2 "$(gate_rc --link .git/hooks -- true)"
check "usage: absolute --tools" 2 "$(gate_rc --tools /etc/hosts -- true)"

finish
