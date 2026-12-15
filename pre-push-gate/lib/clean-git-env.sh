# shellcheck shell=bash
# clean-git-env.sh -- source this to drop every variable that points git at a
# particular repository. Git exports GIT_DIR, GIT_INDEX_FILE, GIT_WORK_TREE,
# GIT_PREFIX and friends to the hooks it runs (githooks(5), "ENVIRONMENT
# VARIABLES"); a test suite or check that inherits them sends its `git init`,
# `git commit` and `git config` to the CALLER'S repository instead of its own
# temp repo (a pre-push run once committed junk to the real branch and
# rewrote .git/config).
#
# The gate sources it before it runs the check; a suite can source it too (see
# the README, "Sourcing the helpers from a suite").
#
# Unset: everything `git rev-parse --local-env-vars` lists (the full
# repo-local set for the installed git), plus the quarantine path and the
# push options, which git sets for hooks but does not list there.

clean_git_env() {
  local v
  # shellcheck disable=SC2046
  unset $(git rev-parse --local-env-vars 2>/dev/null) \
    GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_PREFIX GIT_OBJECT_DIRECTORY \
    GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_COMMON_DIR GIT_QUARANTINE_PATH \
    GIT_PUSH_OPTION_COUNT GIT_NAMESPACE GIT_CEILING_DIRECTORIES
  for v in $(compgen -e | grep '^GIT_PUSH_OPTION_' || true); do
    unset "$v"
  done
}
clean_git_env
