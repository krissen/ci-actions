#!/usr/bin/env bash
# Test suite for lib/clean-git-env.sh. Git exports GIT_DIR, GIT_INDEX_FILE, ...
# to hooks; a check that inherits them runs its temp-repo git commands against
# the caller's repository. This checks that the helper unsets every such
# variable, and that a script which sources it leaves a sacrificial repository
# named by GIT_DIR untouched (and one that does not, does not).
#
# Run: pre-push-gate/tests/git_env_test.sh

set -u
# shellcheck source=lib.sh
. "${BASH_SOURCE[0]%/*}/lib.sh"

vars="GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_PREFIX GIT_OBJECT_DIRECTORY
GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_COMMON_DIR GIT_QUARANTINE_PATH
GIT_PUSH_OPTION_COUNT GIT_PUSH_OPTION_0 GIT_PUSH_OPTION_1 GIT_IMPLICIT_WORK_TREE
GIT_NAMESPACE GIT_CEILING_DIRECTORIES"
left=$(
  for v in $vars; do export "$v=/x"; done
  # shellcheck source=../lib/clean-git-env.sh
  . "$REPO/pre-push-gate/lib/clean-git-env.sh"
  for v in $vars; do [ -z "${!v+set}" ] || printf '%s ' "$v"; done
)
check "the helper unsets every hook variable" "" "$left"

# Variables that are not about the repository stay.
kept=$(
  export GIT_AUTHOR_NAME=keep GIT_CONFIG_GLOBAL=/dev/null HOME_MARK=keep
  # shellcheck source=../lib/clean-git-env.sh
  . "$REPO/pre-push-gate/lib/clean-git-env.sh"
  echo "$GIT_AUTHOR_NAME $GIT_CONFIG_GLOBAL $HOME_MARK"
)
check "author and config variables are kept" "keep /dev/null keep" "$kept"

S="$WORK/sacrificial"
git init -q -b main "$S"
git -C "$S" commit -q --allow-empty -m base
snap() {
  {
    git -C "$S" for-each-ref
    git -C "$S" symbolic-ref -q HEAD
    cat "$S/.git/config"
    git -C "$S" log --oneline
  } 2>&1
}
# shellcheck disable=SC2016 # the single quotes keep $d and $? for the inner shell
leaky='d=$(mktemp -d); cd "$d" && git init -q && git config user.name junk && git remote add github https://example.invalid/x && git commit -q --allow-empty -m junk; rc=$?; cd /; rm -rf "$d"; exit $rc'
before=$(snap)
(
  export GIT_DIR="$S/.git" GIT_WORK_TREE="$S" GIT_INDEX_FILE="$S/.git/index" GIT_PREFIX=""
  bash -c ". '$REPO/pre-push-gate/lib/clean-git-env.sh'; $leaky"
)
check "a script that sources the helper leaves the repository alone" "$before" "$(snap)"
(
  export GIT_DIR="$S/.git" GIT_WORK_TREE="$S" GIT_INDEX_FILE="$S/.git/index" GIT_PREFIX=""
  bash -c "$leaky" >/dev/null 2>&1
)
check "the same script without the helper does reach it (the test can fail)" 1 "$([ "$before" = "$(snap)" ] && echo 0 || echo 1)"

finish
