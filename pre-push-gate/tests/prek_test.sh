#!/usr/bin/env bash
# Test of the hook through a real prek. The hook source is a copy of this
# repository's .pre-commit-hooks.yaml and pre-push-gate/ (without the tests),
# committed to a throwaway repository and used as a `repo: file://...` with its
# commit as `rev`, exactly as a consumer would use github.com/<owner>/ci-actions.
# The victim repository has prek installed as its pre-push hook and is pushed
# from a linked worktree, with a check that does what a suite does (git init,
# git config, git commit in a temp directory). The victim's branches, tags and
# config must come out untouched.
#
# prek is required in CI (REQUIRE_PREK=1) and skipped with a note elsewhere.
#
# Run: pre-push-gate/tests/prek_test.sh

set -u
# shellcheck source=lib.sh
. "${BASH_SOURCE[0]%/*}/lib.sh"

if ! command -v prek >/dev/null 2>&1; then
  if [ "${REQUIRE_PREK:-}" = 1 ]; then
    echo "FAIL: prek is not installed (REQUIRE_PREK=1)" >&2
    exit 1
  fi
  echo "SKIP: prek is not installed"
  exit 0
fi
echo "prek: $(prek --version)"

mkdir "$WORK/tmp"
export TMPDIR="$WORK/tmp"
export PREK_HOME="$WORK/prekhome" PRE_COMMIT_HOME="$WORK/prekhome"

# The hook source: what a release tag would contain, minus the tests.
src="$WORK/src"
git init -q -b main "$src"
cp "$REPO/.pre-commit-hooks.yaml" "$src/"
cp -R "$REPO/pre-push-gate" "$src/"
rm -rf "${src:?}/pre-push-gate/tests"
git -C "$src" add -A
git -C "$src" commit -q -m "hook source"
rev=$(git -C "$src" rev-parse HEAD)

git init -q --bare "$WORK/remote.git"
git init -q -b main "$WORK/victim"
cd "$WORK/victim" || exit 1
log="$WORK/log"
failflag="$WORK/fail"
cmdfile="$WORK/check.sh"
cat >"$cmdfile" <<CHECK
#!/bin/sh
# What a suite does, plus a log of where it ran and what it saw.
{ pwd; git rev-parse HEAD; env | grep -c '^PRE_COMMIT'; } >> "$log"
d=\$(mktemp -d) || exit 1
cd "\$d" || exit 1
git init -q && git config user.name junk && git remote add github https://example.invalid/x && git commit -q --allow-empty -m junk || exit 1
cd / && rm -rf "\$d"
[ ! -e "$failflag" ]
CHECK
chmod +x "$cmdfile"
printf 'bash\n' >.gate-tools
cat >.pre-commit-config.yaml <<CONFIG
repos:
  - repo: file://$src
    rev: $rev
    hooks:
      - id: pre-push-gate
        args: [--tools, .gate-tools, --setup-hint, "make setup", --timeout, "120", --, "$cmdfile"]
CONFIG
git add .
git commit -q -m base
git remote add origin "$WORK/remote.git"
prek install --hook-type pre-push >"$WORK/install.out" 2>&1
check "prek installs the pre-push hook" 0 "$?"

git worktree add -q "$WORK/vwt" -b feature
# The pushed branch and its remote-tracking ref move by design; the victim's main, tags,
# config and HEADs must not.
snap() { {
  git for-each-ref refs/heads/main refs/tags
  git symbolic-ref -q HEAD
  cat .git/config
  git -C "$WORK/vwt" symbolic-ref -q HEAD
} 2>&1; }
push() { # push REF...: from the linked worktree, output in $WORK/out
  (cd "$WORK/vwt" && git push -q origin "$@" >"$WORK/out" 2>&1)
  echo $?
}
wtcount() { git worktree list | wc -l | tr -d '[:space:]'; }
leftovers() { find "$TMPDIR" -mindepth 1 -maxdepth 1 | wc -l | tr -d '[:space:]'; }
logcount() { wc -l <"$log" | tr -d '[:space:]'; }

cd "$WORK/vwt" || exit 1
echo change >f
git add f
git commit -q -m change
pushed=$(git rev-parse HEAD)
cd "$WORK/victim" || exit 1
before=$(snap)
wt_before=$(wtcount)

check "prek: a good push goes through" 0 "$(push feature)"
check "prek: the remote has the commit" "$pushed" "$(git --git-dir="$WORK/remote.git" rev-parse feature)"
check "prek: the check ran once" 1 "$(grep -c "^$pushed\$" "$log")"
check "prek: not in the linked worktree or the victim" 0 "$(grep -c -e "^$WORK/vwt\$" -e "^$WORK/victim\$" "$log")"
check "prek: no PRE_COMMIT variable reached the check" 1 "$(grep -c '^0$' "$log")"
check "prek: the victim's branches, tags and config are untouched" "$before" "$(snap)"
check "prek: no worktree or temp directory left" "$wt_before/0" "$(wtcount)/$(leftovers)"
check "prek: the state is under the common git dir" 1 "$(grep -c "^$(git rev-parse "$pushed^{tree}") " .git/pre-push-gate-passed)"

# The same tree again skips.
(cd "$WORK/vwt" && git commit -q --allow-empty -m same-tree)
check "prek: the same tree pushes" 0 "$(push feature)"
check "prek: ... and skips the run" 1 "$(grep -c "^$pushed\$" "$log")"
check "prek: ... and says so" 1 "$(grep -c 'already passed' "$WORK/out")"

# A failing check blocks the push and names the bypass.
(cd "$WORK/vwt" && echo more >>f && git commit -q -am more)
touch "$failflag"
remote_before=$(git --git-dir="$WORK/remote.git" rev-parse feature)
check "prek: a failing check blocks" 1 "$(push feature)"
check "prek: the remote did not move" "$remote_before" "$(git --git-dir="$WORK/remote.git" rev-parse feature)"
check "prek: the bypass is named" yes "$(grep -q -- '--no-verify' "$WORK/out" && echo yes)"
check "prek: the victim is still untouched" "$before" "$(snap)"
rm "$failflag"
check "prek: the fixed check lets it through" 0 "$(push feature)"

# A tool the PUSHED commit needs is missing: blocked before the check, with the hint.
runs_before=$(logcount)
(cd "$WORK/vwt" && printf 'bash\nno-such-tool-xyz\n' >.gate-tools && git commit -q -am "tool list")
check "prek: a missing tool blocks" 1 "$(push feature)"
check "prek: ... naming the tool and the setup hint" 2 "$(grep -c -e 'no-such-tool-xyz' -e 'run: make setup' "$WORK/out")"
check "prek: ... before the check ran" "$runs_before" "$(logcount)"

# Several refs in one push through prek. NOT a pass/fail check: prek hands the
# hook one ref (the first) and no ref lines on stdin, so the other refs are not
# tested (measured with prek 0.6.1; pre-commit does the same). The README says
# so. This prints what the installed prek does, so a change shows in the log.
(cd "$WORK/vwt" && printf 'bash\n' >.gate-tools && git commit -q -am "tools back" && git checkout -q -b multi1 && echo m1 >m1 && git add m1 && git commit -q -m m1 && git checkout -q -b multi2 && echo m2 >m2 && git add m2 && git commit -q -m m2)
runs_before=$(logcount)
push multi1 multi2 >/dev/null
echo "NOTE: a push of 2 new refs through prek ran the gate $(( ($(logcount) - runs_before) / 3 )) time(s) (3 log lines per run)"
run_lines_after_multi=$(logcount)
git -C "$WORK/vwt" checkout -q feature

# Deleting a branch runs nothing.
touch "$failflag"
check "prek: a branch deletion passes" 0 "$(push --delete feature)"
check "prek: ... and runs nothing" "$run_lines_after_multi" "$(logcount)"
rm "$failflag"
check "prek: the victim is untouched after all of it" "$before" "$(snap)"

finish
