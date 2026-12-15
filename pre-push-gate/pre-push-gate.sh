#!/usr/bin/env bash
# pre-push-gate.sh -- run a command (the test suites) on the pushed commit, in
# a throwaway worktree, before a push; block the push when it fails.
#
# Usage (a prek / pre-commit hook, stage pre-push; see the README):
#   pre-push-gate.sh [--tools FILE] [--setup-hint TEXT] [--timeout SECONDS]
#                    [--prepare CMD] [--link PATH]... -- COMMAND [ARG...]
#
# Behaviour:
#   - a push that only deletes branches/tags does nothing;
#   - the pushed commit is the one on stdin (ref lines "<lref> <lsha> <rref>
#     <rsha>", read when stdin is not a terminal), else PRE_COMMIT_TO_REF, else
#     the ref in PRE_COMMIT_LOCAL_BRANCH, else HEAD;
#   - the command runs in a throwaway detached worktree of that commit, like a
#     fresh clone: uncommitted edits, a file never `git add`ed or another
#     checked-out branch cannot make a tree pass that the push does not
#     contain. The worktree is removed afterwards, also on INT/TERM/HUP;
#   - a run that leaves any change in the worktree (an autofix, a generated
#     file) fails: the pushed tree was not clean;
#   - the tree id of each passing commit is stored, together with a hash of the
#     command line, under the git common dir (shared by all worktrees). Pushing
#     the same tree with the same command again skips the run; a changed
#     command does not inherit an old pass;
#   - the run is bounded (--timeout, default 3600 s); on timeout the whole
#     process group is killed;
#   - the command runs with a clean git environment and without PRE_COMMIT* or
#     PREK_HOOK_* variables, so a suite's own `git init`/`git config` and a nested prek
#     cannot reach the pushed repository;
#   - bypass: `git push --no-verify` (skips the tests, and the messages say so).
#
# Arguments are never passed through eval. The command after `--` runs as argv.
# --prepare is a shell string (bash -c) from your own config, run in the
# worktree before the command, under the same timeout.
#
# The command can source the helpers in "$PRE_PUSH_GATE_LIB" (clean-git-env.sh,
# run-timeout.sh). PRE_PUSH_GATE_COMMIT holds the commit under test.
#
# Exit: 0 pass or nothing to do, 1 blocked, 2 usage error.

set -u

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)

# is_zero_oid VALUE: git's "no object" for a deleted ref, all zeros whatever
# the object format (40 for SHA-1, 64 for SHA-256).
is_zero_oid() {
  case "$1" in
    '' | *[!0]*) return 1 ;;
    *) return 0 ;;
  esac
}

# shellcheck source=lib/run-timeout.sh
. "$here/lib/run-timeout.sh"

die() {
  {
    echo "pre-push-gate: $*"
    echo "pre-push-gate: bypass with 'git push --no-verify' -- this skips the tests."
  } >&2
  exit 1
}

usage() {
  {
    [ "$#" -gt 0 ] && echo "pre-push-gate: $*"
    echo "usage: pre-push-gate.sh [--tools FILE] [--setup-hint TEXT] [--timeout SECONDS]"
    echo "                        [--prepare CMD] [--link PATH]... -- COMMAND [ARG...]"
  } >&2
  exit 2
}

tools_file=""
setup_hint=""
check_timeout=3600
prepare=""
links=()
cmd=()
while [ "$#" -gt 0 ]; do
  case "$1" in
    --tools | --setup-hint | --timeout | --prepare | --link)
      [ "$#" -ge 2 ] || usage "$1 needs a value"
      case "$1" in
        --tools) tools_file=$2 ;;
        --setup-hint) setup_hint=$2 ;;
        --timeout) check_timeout=$2 ;;
        --prepare) prepare=$2 ;;
        --link) links+=("$2") ;;
      esac
      shift 2
      ;;
    --)
      shift
      cmd=("$@")
      break
      ;;
    *) usage "unknown argument '$1' (the command goes after --)" ;;
  esac
done
[ "${#cmd[@]}" -gt 0 ] || usage "no command: put it after --"
case "$check_timeout" in '' | *[!0-9]* | 0) usage "--timeout needs a positive number of seconds, got '$check_timeout'" ;; esac

# repo_path VALUE WHAT: a path inside the repository (relative, no '..', not .git).
repo_path() {
  case "$1" in
    '' | /* | .. | ../* | */.. | */../* | .git | .git/* | ./.git | ./.git/*)
      usage "$2 must be a path inside the repository, got '$1'"
      ;;
  esac
}
[ -z "$tools_file" ] || repo_path "$tools_file" "--tools"
for l in ${links[@]+"${links[@]}"}; do repo_path "$l" "--link"; done

top=$(git rev-parse --show-toplevel 2>/dev/null) || die "not inside a git work tree"
cd "$top" || die "cannot enter $top"

common=$(git rev-parse --git-common-dir) || die "cannot find the git directory"
case "$common" in
  /*) ;;
  *) common="$top/$common" ;;
esac
state="$common/pre-push-gate-passed"

# The state key: tree id plus a hash of everything that decides what is run.
# NUL-separated, so no argument can run into the next.
cmd_key=$(
  {
    printf 'v1\0%s\0%s\0' "$tools_file" "$prepare"
    for l in ${links[@]+"${links[@]}"}; do printf 'link\0%s\0' "$l"; done
    printf 'cmd\0'
    printf '%s\0' "${cmd[@]}"
  } | git hash-object --stdin
) || die "cannot hash the command line"

# Pushed objects: from stdin ref lines when given, else the environment.
shas=()
saw_ref=0
if [ ! -t 0 ]; then
  while IFS=' ' read -r -t 2 _lref lsha _rref _rsha; do
    [ -n "${lsha:-}" ] || continue
    saw_ref=1
    is_zero_oid "$lsha" || shas+=("$lsha")
  done
fi
if [ "$saw_ref" -eq 1 ] && [ "${#shas[@]}" -eq 0 ]; then
  echo "pre-push-gate: only deletions pushed, nothing to check" >&2
  exit 0
fi
if [ "${#shas[@]}" -eq 0 ]; then
  if is_zero_oid "${PRE_COMMIT_TO_REF:-}" || [ "${PRE_COMMIT_LOCAL_BRANCH:-}" = "(delete)" ]; then
    echo "pre-push-gate: only deletions pushed, nothing to check" >&2
    exit 0
  fi
  shas+=("${PRE_COMMIT_TO_REF:-${PRE_COMMIT_LOCAL_BRANCH:-HEAD}}")
fi

# Resolve to commits, drop repeats.
commits=()
for sha in "${shas[@]}"; do
  c=$(git rev-parse --verify -q "$sha^{commit}") || die "cannot resolve pushed object $sha"
  dup=0
  for have in ${commits[@]+"${commits[@]}"}; do [ "$have" = "$c" ] && dup=1; done
  [ "$dup" -eq 1 ] || commits+=("$c")
done

# The user's git configuration must not decide the verdict. Every git call that
# builds the checkout or judges it is made with these overrides. They are the
# settings that git's documentation says change what is written to the working
# tree or how a change is detected, set to their defaults:
#   content written:    core.autocrlf, core.eol, core.safecrlf, core.attributesFile,
#                       core.sparseCheckout, core.sparseCheckoutCone
#   change detection:   core.ignoreStat, core.trustctime, core.checkStat,
#                       core.fsmonitor, core.untrackedCache, core.splitIndex,
#                       core.excludesFile (untracked files are listed with the
#                       committed .gitignore files only, see below)
#                       submodule.<name>.ignore and diff.ignoreSubmodules (status is
#                       run with --ignore-submodules=none)
#   side effects:       core.hooksPath
# What is left to the configuration is what describes the filesystem:
# core.filemode, core.symlinks, core.ignorecase, and the clone's own
# .git/info/attributes. The tests (git_config_test.sh) cross every setting
# above with four outcomes: the committed bytes arrive, a clean command passes,
# an autofix blocks, a generated file blocks.
GATE_GIT=(-c core.hooksPath=/dev/null -c core.fsmonitor=false
  -c core.autocrlf=false -c core.eol=lf -c core.safecrlf=false
  -c core.attributesFile=/dev/null -c core.excludesFile=/dev/null
  -c core.sparseCheckout=false -c core.sparseCheckoutCone=false
  -c core.untrackedCache=false -c core.splitIndex=false
  -c core.ignoreStat=false -c core.trustctime=true -c core.checkStat=default)

tmp_root=""
wt=""
child=""
made=() # the links this run created (never a path the commit tracks)

# unlink_links: remove the symlinks made by --link. What they point at is the
# caller's, so they go before the worktree does (a symlink, never its target).
unlink_links() {
  local l
  [ -n "$wt" ] || return 0
  for l in ${made[@]+"${made[@]}"}; do
    [ -L "${wt:?}/${l:?}" ] && rm -f "${wt:?}/${l:?}"
  done
  return 0
}

cleanup() {
  if [ -n "$child" ]; then
    # TERM the command's own supervisor (run_timeout: it kills the whole
    # process group) and wait for the subshell around it, so nothing outlives us.
    pkill -TERM -P "$child" 2>/dev/null || kill -TERM "$child" 2>/dev/null
    wait "$child" 2>/dev/null
    child=""
  fi
  if [ -n "$wt" ]; then
    unlink_links
    git worktree remove --force "$wt" >/dev/null 2>&1
    wt=""
  fi
  [ -n "$tmp_root" ] && rm -rf "${tmp_root:?}"
  tmp_root=""
}
trap cleanup EXIT
trap 'exit 143' INT TERM HUP

# record TREE: keep the last 50 passing (tree, command) pairs.
# The temp file is unique per process and replaced by rename, so two pushes at
# once cannot corrupt the file; at worst one of them loses its line (harmless:
# the tree is tested again).
record() {
  local tmp="$state.$$"
  {
    { grep -vxF "$1 $cmd_key" "$state" 2>/dev/null || true; }
    printf '%s %s\n' "$1" "$cmd_key"
  } | tail -n 50 >"$tmp" && mv -f "$tmp" "$state"
  rm -f "$tmp"
}

for commit in "${commits[@]}"; do
  tree=$(git rev-parse "$commit^{tree}") || die "cannot read the tree of $commit"
  if [ -f "$state" ] && grep -qxF "$tree $cmd_key" "$state"; then
    echo "pre-push-gate: tree $tree already passed with this command, skipping the run" >&2
    continue
  fi

  tmp_root=$(mktemp -d "$(dirname "${TMPDIR:-/tmp}/.")/pre-push-gate.XXXXXX") || die "cannot make a temp directory"
  wt="$tmp_root/wt"
  # The one git command that must act on the pushed repository, so GIT_DIR (and
  # the like) stays. GIT_INDEX_FILE, GIT_WORK_TREE and GIT_PREFIX go: they name
  # the CALLER'S index and checkout, and `worktree add` would write the new
  # checkout's index into the caller's.
  # --no-checkout, then read-tree: `worktree add` would run the clone's
  # post-checkout hook (and any hook the user's config names); read-tree runs
  # none. The checkout itself is made with GATE_GIT (see above).
  env -u GIT_INDEX_FILE -u GIT_WORK_TREE -u GIT_PREFIX \
    git "${GATE_GIT[@]}" worktree add -q --detach --no-checkout "$wt" "$commit" >&2 || die "cannot create a worktree of $commit"
  (
    . "$here/lib/clean-git-env.sh"
    cd "$wt" && git "${GATE_GIT[@]}" read-tree -u --reset HEAD
  ) >&2 || die "cannot check out $commit"

  # Tools first, listed in the PUSHED commit (not the checkout): a missing tool
  # would otherwise fail a suite minutes in.
  # Per commit: each pushed ref has its own list.
  if [ -n "$tools_file" ]; then
    [ -r "$wt/$tools_file" ] || die "the tool list '$tools_file' is not in the pushed commit ${commit:0:12}"
    if ! tools_out=$("$here/lib/check-tools.sh" "$wt/$tools_file" "$setup_hint" 2>&1); then
      printf '%s\n' "$tools_out" | sed 's/^/pre-push-gate: /' >&2
      die "a tool the gate needs is missing or too old (list: $tools_file)."
    fi
  fi

  # Ignored directories the command needs (.venv, node_modules) are linked in
  # from the calling checkout. Not for a path the commit itself tracks.
  made=()
  for l in ${links[@]+"${links[@]}"}; do
    if [ -e "$wt/$l" ] || [ -L "$wt/$l" ]; then
      echo "pre-push-gate: --link $l is tracked in the pushed commit, not linking it" >&2
    elif [ -e "$top/$l" ]; then
      mkdir -p "$(dirname "$wt/$l")" || die "cannot link $l"
      ln -s "$top/$l" "$wt/$l" || die "cannot link $l"
      made+=("$l")
    else
      echo "pre-push-gate: --link $l: '$top/$l' does not exist, skipping" >&2
    fi
  done

  echo "pre-push-gate: running '${cmd[*]}' on ${commit:0:12} (tree $tree) in a throwaway worktree" >&2
  echo "pre-push-gate: (bypass with 'git push --no-verify'; that skips the tests)" >&2

  # Run in the background and wait, so a signal reaches the trap at once
  # instead of after the command. The wrapper runs --prepare, then the command
  # as argv; both under one timeout.
  (
    # shellcheck source=lib/clean-git-env.sh
    . "$here/lib/clean-git-env.sh"
    while IFS= read -r v; do unset "$v"; done < <(compgen -e | grep -E '^(PRE_COMMIT(_|$)|PREK_HOOK_)' || true)
    export PRE_PUSH_GATE_LIB="$here/lib" PRE_PUSH_GATE_COMMIT="$commit"
    cd "$wt" || exit 1
    run_timeout "$check_timeout" bash -c '
      if [ -n "$1" ]; then
        bash -c "$1" || { echo "pre-push-gate: --prepare failed" >&2; exit 125; }
      fi
      shift
      exec "$@"' _ "$prepare" "${cmd[@]}" </dev/null
  ) &
  child=$!
  wait "$child"
  rc=$?
  child=""
  case "$rc" in
    0) ;;
    124) die "'${cmd[*]}' timed out after ${check_timeout}s, push blocked." ;;
    *) die "'${cmd[*]}' failed (status $rc), push blocked." ;;
  esac

  # An autofix or a generated file means the pushed tree was not clean. The
  # links are our own doing and are not counted.
  excludes=()
  for l in ${made[@]+"${made[@]}"}; do excludes+=(":(exclude)$l"); done
  # Tracked changes from status; untracked files from ls-files with only the
  # committed .gitignore files as excludes. status would also honour the
  # clone's .git/info/exclude and the user's core.excludesFile, so a command
  # could leave a file there unnoticed.
  changed=$(
    . "$here/lib/clean-git-env.sh"
    cd "$wt" || exit 1
    # status compares with the CURRENT HEAD, which the command may have moved
    # (an auto-commit of its own fixes): the tested content must be the pushed one.
    now=$(git "${GATE_GIT[@]}" rev-parse HEAD)
    [ "$now" = "$commit" ] || echo "HEAD moved from ${commit:0:12} to ${now:0:12}"
    git "${GATE_GIT[@]}" status --porcelain --untracked-files=no --ignore-submodules=none -- . ${excludes[@]+"${excludes[@]}"}
    git "${GATE_GIT[@]}" ls-files --others --exclude-per-directory=.gitignore -- . ${excludes[@]+"${excludes[@]}"} | sed 's/^/?? /'
  )
  if [ -n "$changed" ]; then
    {
      echo "pre-push-gate: '${cmd[*]}' passed but changed the checkout of ${commit:0:12} (an autofix, a generated file or a commit of its own):"
      printf '%s\n' "$changed" | head -n 10 | sed 's/^/pre-push-gate:   /'
    } >&2
    die "the pushed tree was not clean; apply the fix, commit and push again."
  fi

  unlink_links
  git worktree remove --force "$wt" >/dev/null 2>&1
  wt=""
  rm -rf "${tmp_root:?}"
  tmp_root=""
  record "$tree"
  echo "pre-push-gate: passed, recorded tree $tree" >&2
done
exit 0
