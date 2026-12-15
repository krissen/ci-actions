#!/usr/bin/env bash
# Matrix: the user's git configuration must not decide the gate's verdict or
# write into the pushed repository. Each cell sets one setting (in the global
# configuration, the clone's configuration, the clone's hooks or info/exclude)
# and checks one consequence, with a control that shows the setting does take
# effect for plain git in the same repository (so a cell cannot pass because
# the setting did nothing).
#
# Gate git calls covered: the checkout (worktree add + read-tree), the
# clean-tree check (status + ls-files). Left to the configuration on purpose,
# because they describe the filesystem: core.filemode, core.symlinks,
# core.ignorecase, and the clone's .git/info/attributes.
#
# Run: pre-push-gate/tests/git_config_test.sh

set -u
# shellcheck source=lib.sh
. "${BASH_SOURCE[0]%/*}/lib.sh"

mkdir "$WORK/tmp"
export TMPDIR="$WORK/tmp"
globalcfg="$WORK/gitconfig"
: >"$globalcfg"
export GIT_CONFIG_GLOBAL="$globalcfg"

git init -q -b main "$WORK/w"
cd "$WORK/w" || exit 1
printf 'one\n' >f
git add f
git commit -q -m one
head_sha() { git rev-parse HEAD; }
gate() { # gate ARG... -- CMD: run the gate on HEAD; status printed, output in $WORK/out
  PRE_COMMIT_TO_REF=$(head_sha) "$BASH" "$GATE" "$@" </dev/null >"$WORK/out" 2>&1
  echo $?
}
n=0
newtree() { # a new tree for every cell, so no cell skips on an earlier pass
  n=$((n + 1))
  echo "cell $n" >>f
  git add f # explicit: -a would miss the change under core.ignoreStat
  git commit -q -m "cell $n" >/dev/null
}
unclean() { grep -c 'not clean' "$WORK/out"; }
gen='echo gen > generated.txt'
leftovers() { find "$TMPDIR" -mindepth 1 -maxdepth 1 | wc -l | tr -d '[:space:]'; }

# --- control: nothing configured -------------------------------------------
newtree
check "control: a generated file blocks" 1 "$(gate -- sh -c "$gen")"
check "control: ... as an unclean tree" 1 "$(unclean)"
newtree
check "control: a clean command passes" 0 "$(gate -- true)"

# --- status.showUntrackedFiles=no (global and clone) -------------------------
git config --global status.showUntrackedFiles no
newtree
echo gen >generated.txt
check "control: plain git status hides the file with showUntrackedFiles=no" "" "$(git status --porcelain)"
rm generated.txt
check "status.showUntrackedFiles=no (global): still blocked" 1 "$(gate -- sh -c "$gen")"
git config --global --unset status.showUntrackedFiles
git config status.showUntrackedFiles no
newtree
check "status.showUntrackedFiles=no (clone): still blocked" 1 "$(gate -- sh -c "$gen")"
git config --unset status.showUntrackedFiles

# --- core.excludesFile naming the generated file ----------------------------
printf 'generated.txt\n' >"$WORK/global-ignore"
git config --global core.excludesFile "$WORK/global-ignore"
newtree
echo gen >generated.txt
check "control: plain git status hides a globally ignored file" "" "$(git status --porcelain)"
rm generated.txt
check "core.excludesFile: a globally ignored generated file still blocks" 1 "$(gate -- sh -c "$gen")"
git config --global --unset core.excludesFile

# --- the clone's .git/info/exclude (shared by every worktree) ----------------
printf 'generated.txt\n' >>.git/info/exclude
newtree
echo gen >generated.txt
check "control: plain git status hides a file in info/exclude" "" "$(git status --porcelain)"
rm generated.txt
check "info/exclude: a generated file in it still blocks" 1 "$(gate -- sh -c "$gen")"
# The committed .gitignore still counts: an ignored build directory is fine.
printf 'build/\n' >.gitignore
git add .gitignore
git commit -q -m ignore
check "gitignore: a generated file in an ignored directory passes" 0 "$(gate -- sh -c 'mkdir build && echo x > build/out')"
: >.git/info/exclude

# --- hooks: the clone's post-checkout and core.hooksPath ---------------------
mark="$WORK/hook-ran"
printf '#!/bin/sh\necho clone >> "%s"\n' "$mark" >.git/hooks/post-checkout
chmod +x .git/hooks/post-checkout
mkdir "$WORK/hooks"
printf '#!/bin/sh\necho global >> "%s"\n' "$mark" >"$WORK/hooks/post-checkout"
chmod +x "$WORK/hooks/post-checkout"
newtree
rm -f "$mark"
git worktree add -q --detach "$WORK/ctrl" HEAD
check "control: plain worktree add runs the clone's post-checkout hook" clone "$(cat "$mark")"
git worktree remove --force "$WORK/ctrl"
rm -f "$mark"
check "post-checkout in the clone: the gate passes" 0 "$(gate -- true)"
check "post-checkout in the clone: it did not run" "" "$(cat "$mark" 2>/dev/null)"
git config --global core.hooksPath "$WORK/hooks"
newtree
rm -f "$mark"
check "core.hooksPath: the gate passes" 0 "$(gate -- true)"
check "core.hooksPath: its post-checkout did not run" "" "$(cat "$mark" 2>/dev/null)"
git config --global --unset core.hooksPath
rm -f .git/hooks/post-checkout

# --- core.fsmonitor naming a hook script -------------------------------------
fsm="$WORK/fsmonitor.sh"
printf '#!/bin/sh\necho called >> "%s"\nexit 1\n' "$WORK/fsm-ran" >"$fsm"
chmod +x "$fsm"
git config --global core.fsmonitor "$fsm"
newtree
rm -f "$WORK/fsm-ran"
git status --porcelain >/dev/null 2>&1
check "control: plain git status calls the fsmonitor hook" yes "$([ -e "$WORK/fsm-ran" ] && echo yes)"
rm -f "$WORK/fsm-ran"
check "core.fsmonitor: the gate passes" 0 "$(gate -- true)"
check "core.fsmonitor: the hook was not called in the throwaway worktree" "" "$([ -e "$WORK/fsm-ran" ] && echo called)"
git config --global --unset core.fsmonitor

# --- line endings: autocrlf and global attributes -----------------------------
crcheck="[ \"\$(grep -c \"\$(printf '\\r')\" f)\" = 0 ]"
git config --global core.autocrlf true
newtree
git worktree add -q --detach "$WORK/ctrl" HEAD
check "control: plain checkout converts to CRLF with autocrlf=true" yes "$(grep -q "$(printf '\r')" "$WORK/ctrl/f" && echo yes)"
git worktree remove --force "$WORK/ctrl"
check "core.autocrlf=true: the command sees the committed bytes" 0 "$(gate -- sh -c "$crcheck")"
git config --global --unset core.autocrlf
printf '* text eol=crlf\n' >"$WORK/global-attributes"
git config --global core.attributesFile "$WORK/global-attributes"
newtree
git worktree add -q --detach "$WORK/ctrl" HEAD
check "control: plain checkout converts with a global attributes file" yes "$(grep -q "$(printf '\r')" "$WORK/ctrl/f" && echo yes)"
git worktree remove --force "$WORK/ctrl"
check "core.attributesFile: the command sees the committed bytes" 0 "$(gate -- sh -c "$crcheck")"
git config --global --unset core.attributesFile

# --- the matrix: every setting x four outcomes --------------------------------
# Each setting goes into the global configuration in turn, with committed
# attributes that make f a text file (so eol/autocrlf conversions apply). The
# four outcomes: the command sees the committed bytes, a clean command passes,
# an autofix blocks, a generated file blocks.
printf '* text\n' >.gitattributes
git add .gitattributes
git commit -q -m attributes
printf 'generated.txt\n' >"$WORK/ignore-generated"
printf '* text eol=crlf\n' >"$WORK/attr-crlf"
settings="core.autocrlf=true core.autocrlf=input core.eol=crlf core.safecrlf=true
core.ignoreStat=true core.trustctime=false core.checkStat=minimal core.splitIndex=true
core.untrackedCache=true core.sparseCheckout=true core.sparseCheckoutCone=true
core.hooksPath=$WORK/hooks core.fsmonitor=$fsm
core.excludesFile=$WORK/ignore-generated core.attributesFile=$WORK/attr-crlf
status.showUntrackedFiles=no status.showUntrackedFiles=normal"
for kv in $settings; do
  key=${kv%%=*}
  val=${kv#*=}
  git config --global "$key" "$val"
  newtree
  check "matrix $kv: the committed bytes arrive" 0 "$(gate -- sh -c "$crcheck")"
  check "matrix $kv: a clean command passes" 0 "$(gate -- true)"
  check "matrix $kv: an autofix blocks" 1 "$(gate -- sh -c 'echo fixed >> f')"
  check "matrix $kv: ... as an unclean tree" 1 "$(unclean)"
  check "matrix $kv: a generated file blocks" 1 "$(gate -- sh -c "$gen")"
  git config --global --unset "$key"
done
check "matrix: no temp directory left" 0 "$(leftovers)"

# --- submodules: ignore settings must not hide a change inside one ---------------
git init -q -b main "$WORK/subsrc"
(cd "$WORK/subsrc" && echo s >s.txt && git add s.txt && git commit -q -m s)
git -c protocol.file.allow=always submodule add -q "$WORK/subsrc" sub >/dev/null 2>&1
git commit -q -m "add submodule"
prep='git -c protocol.file.allow=always submodule update --init -q'
touch_sub='echo changed > sub/s.txt'
check "submodule control: without any setting a change inside it blocks" 1 "$(gate --prepare "$prep" -- sh -c "$touch_sub")"
git -c protocol.file.allow=always submodule update --init -q
echo changed >sub/s.txt
check "control: plain git status shows a changed submodule" " M sub" "$(git status --porcelain --untracked-files=no | grep sub)"
git config submodule.sub.ignore all
check "control: ... and hides it with submodule.sub.ignore=all" "" "$(git status --porcelain --untracked-files=no | grep sub)"
git -C sub checkout -q s.txt
check "submodule.sub.ignore=all (clone): a change inside it still blocks" 1 "$(gate --prepare "$prep" -- sh -c "$touch_sub")"
check "submodule.sub.ignore=all (clone): a clean run passes" 0 "$(gate --prepare "$prep" -- true)"
check "submodule: a new file inside it blocks too" 1 "$(gate --prepare "$prep" -- sh -c 'echo n > sub/new.txt')"
git config --unset submodule.sub.ignore
git config --global diff.ignoreSubmodules all
newtree
check "diff.ignoreSubmodules=all (global): a change inside a submodule still blocks" 1 "$(gate --prepare "$prep" -- sh -c "$touch_sub")"
git config --global --unset diff.ignoreSubmodules

# --- the pushed repository itself ---------------------------------------------
snap() { { git for-each-ref; git symbolic-ref -q HEAD; cat .git/config; ls .git/worktrees 2>&1; git status --porcelain; } 2>&1; }
before=$(snap)
newtree
before=$(snap)
check "the gate passes once more" 0 "$(gate -- true)"
check "the pushed repository is untouched (refs, HEAD, config, worktrees, status)" "$before" "$(snap)"
check "no temp directory left" 0 "$(leftovers)"

finish
