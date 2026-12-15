# ci-actions

Shared GitHub Actions and pre-commit hooks for my repositories: [apt-cached](#apt-cached) and [pre-push-gate](#pre-push-gate).

## apt-cached

Installs apt packages from a cache of their `.deb` files instead of going to
the apt mirrors on every run. The mirrors fail and hang: an uncached
`apt-get install` can sit until the job's time limit.

- The cache key is the runner image (`ImageOS`, `ImageVersion`), the
  architecture and the sorted package list. A new runner image is a miss.
- On a hit the cached `.deb` files are installed with `apt-get install --no-download`, in dependency order and without the network.
- On a miss the download runs against the runner's existing package lists
  first. `apt-get update` runs only if that download fails fast; a timeout
  means the mirror hangs, and an update would hang too. Each apt call has its
  own timeout.
- If a download is needed and none of the Ubuntu archive hosts resolves, the action fails (or warns) at once instead of letting apt retry until its timeout.
- An incomplete set of packages is never saved to the cache.

```yaml
- uses: krissen/ci-actions/apt-cached@<sha>
  timeout-minutes: 6
  with:
    packages: pandoc poppler-utils
    commands: pandoc pdftotext
    # required: "false"  # warn instead of failing when the tests skip
```

| input | default | |
|---|---|---|
| `packages` | — | space- or newline-separated |
| `commands` | `""` | must be on `PATH` afterwards |
| `required` | `"true"` | `"false"` turns a failed install into a warning |
| `download-timeout` | `180` | seconds per download attempt |
| `update-timeout` | `90` | seconds for `apt-get update` |

Outputs: `cache-hit`, `installed`.

Pin the action to the full commit SHA of a release tag, with the tag as a comment, and put `timeout-minutes` on the step that uses it as a hard ceiling:

```yaml
- uses: krissen/ci-actions/apt-cached@539cbdf8646f84dd10e5900685794834151cb8f0 # v0.1.0
```

## pre-push-gate

A [prek](https://github.com/j178/prek) / [pre-commit](https://pre-commit.com) hook that runs your test suites on the pushed commit before the push, in a throwaway worktree, and blocks the push when they fail. It is for repositories where CI minutes cost money: GitHub keeps a cheap lint job, the suites run on your machine, and a green run on the pushed tree is the evidence.

```yaml
# .pre-commit-config.yaml
repos:
  - repo: https://github.com/krissen/ci-actions
    rev: v0.2.0 # pin to a release tag
    hooks:
      - id: pre-push-gate
        args: [--tools, .gate-tools, --setup-hint, "make setup", --timeout, "3600", --, make, gate]
```

Everything before `--` is an option of the gate; everything after it is the command, run as argv (never through `eval`, so quotes and `;` in an argument stay text).

| option | default | |
|---|---|---|
| `--tools FILE` | none | tool list, read from the pushed commit (see below); a repository-relative path |
| `--setup-hint TEXT` | none | shown after a missing-tool message, e.g. `make setup` |
| `--timeout SECONDS` | `3600` | the whole process group is killed after this; `--prepare` counts against it |
| `--prepare CMD` | none | shell string (`bash -c`) run in the worktree before the command, for example to build a venv; a non-zero status blocks the push |
| `--link PATH` | none | repeatable; symlink an ignored directory (`.venv`, `node_modules`) from the calling checkout into the worktree. A linked venv with an editable install tests your checkout's source, not the pushed commit: [see below](#--prepare-and---link-what-the-clean-tree-check-sees) |

### Opting in a clone

Hooks are per clone. Either install prek's own hook, `prek install --hook-type pre-push`, or, if you use a global hooks dispatcher that is set up to look for the setting, `git config prek.enabled true` (that setting belongs to such a dispatcher, not to prek itself). Bypass once with `git push --no-verify`; the gate says so every time it blocks.

### Pushing several refs at once

How many of the pushed refs are tested depends on how git reaches the gate:

| how the gate is run | refs tested |
|---|---|
| as git's own `pre-push` hook (`.git/hooks/pre-push` runs the script, or a dispatcher passes git's stdin on) | every ref: git sends all of them as lines on stdin, and a failing one blocks the push |
| through prek or pre-commit as installed by `prek install` | **one: the first.** Both pass the hook a single ref in `PRE_COMMIT_TO_REF` and nothing on stdin. Measured with prek 0.6.1: `git push origin a b c` ran the gate once, on `a` |
| through a dispatcher that runs prek once per pushed ref | every ref, each in its own run |

The gate cannot recover refs the runner does not hand over. If you push several branches in one command, push them one at a time, or run the gate as git's own hook, for example `.git/hooks/pre-push` with `exec path/to/pre-push-gate.sh --tools .gate-tools -- make gate` (copy the `pre-push-gate/` directory into the repository, or into a clone of this one, to have a stable path). The tests cover the first and the second row; the third is the dispatcher's business.

Commits that are already on the remote are a separate case. With `prek install`, a push that only creates a new remote branch or tag at a commit already reachable from a remote-tracking ref runs no hooks at all, the gate included, because prek (like pre-commit) sees no new commits. That happens for a commit pushed earlier with `--no-verify`, or a release tag on a commit that was pushed before the gate was installed. Pushes that update an existing remote ref are not affected: prek checks the range from the remote's tip, so the gate runs. A dispatcher that calls `prek run` for each pushed ref has no such gap. Measured with prek 0.6.1 against a local bare remote: new branch and tag (lightweight and annotated) at an already pushed commit were skipped under `prek install` and ran under a per-ref dispatcher; a fast-forward of an existing remote branch, a new merge commit and a new commit on a new branch ran under both.

### What it does

- The command runs in a detached worktree of the commit being pushed (from the ref lines on stdin, else `PRE_COMMIT_TO_REF`, else `HEAD`), like a fresh clone. Uncommitted edits, a file that was never `git add`ed and another checked-out branch cannot make a tree pass that the push does not contain. The worktree is removed afterwards, also on `INT`, `TERM` and `HUP`.
- A run that leaves any change in the worktree (an autofix, a generated file) fails: the pushed tree was not clean. So does a run that moves `HEAD`, for example by committing its own fixes: what was tested is then not the pushed commit. Files matched by the committed `.gitignore` files are fine, and so is a directory that a tool ignores with its own `.gitignore` (pytest's `.pytest_cache`, a venv), as for `git status`. The command shares the repository's refs and config with your clone, so it can still write there; the gate cannot prevent that, and the test suites should not do it.
- The tree id of each passing commit is stored, together with a hash of the command line, in `pre-push-gate-passed` under the git common directory (shared by all worktrees of the clone). Pushing the same tree again with the same command, such as a rebase without content change, skips the run; a changed command or option does not inherit an old pass. The last 50 passes are kept.
- A push that only deletes refs does nothing.
- The command runs with git's repository variables unset (`GIT_DIR`, `GIT_INDEX_FILE`, ... as listed by `git rev-parse --local-env-vars`) and without `PRE_COMMIT*` and `PREK_HOOK_*`. Otherwise a suite's own `git init` / `git commit` / `git config` lands in the repository being pushed, and a nested `prek run` thinks it is inside the push.
- Your git configuration does not change what is tested or what counts as a change: no `post-checkout` hook runs, line-ending, attribute, exclude and sparse-checkout settings are ignored, and `.git/info/exclude` and the global ignore file cannot hide a generated file. Only the committed `.gitignore` files count. Settings that describe the filesystem (`core.filemode`, `core.symlinks`, `core.ignorecase`) are left as they are, and the command and `--prepare` run with your configuration.
- It needs bash (3.2 is enough), git (the suites use 2.28 or later), python 3 (for the timeout, since macOS has no `timeout`) and `pkill`. The suites in this repository run under the system bash on Linux and macOS.

### The tool list

`--tools .gate-tools` names a file in your repository, read from the pushed commit's worktree, not from your checkout: one tool per line, an optional minimum version, `#` starts a comment.

```text
# tool   minimum version
bash     3.2
git      2.28
python3  3.9
jq
```

The version is the first dotted number in `tool --version`. A missing or too old tool is reported before the command starts, with the `--setup-hint`, instead of failing a suite minutes in.

### `--prepare` and `--link`: what the clean-tree check sees

The check looks at the worktree after the run: tracked changes and files that no committed `.gitignore` covers. A directory that `--prepare` creates is fine if it is ignored. A symlink made by `--link` is not matched by a `.gitignore` pattern with a trailing slash (`.venv/` matches directories only), so the gate leaves the linked paths out of the check itself; anything else the command leaves behind still fails the run. A path that the pushed commit tracks is never linked, and a link whose source is missing is skipped with a warning. The links are removed before the worktree is, and what they point at is never touched by the cleanup. A command that writes through a link writes into your checkout.

**A linked Python venv imports the wrong source.** An editable install (`pip install -e .`) in a linked `.venv` points at your checkout's source tree, not at the pushed commit. Measured on a small package whose pushed commit was broken and whose checkout had an uncommitted fix, the gate with `--link .venv -- .venv/bin/python -m pytest` printed `imported from <your checkout>/src/demo/__init__.py` and passed. The same gate with `-- env PYTHONPATH=src .venv/bin/python -m pytest` imported from the worktree and failed, as it should. Two patterns that import the pushed source:

```yaml
# 1. link the venv, put the pushed source first on the path
args: [--link, .venv, --, env, PYTHONPATH=src, .venv/bin/python, -m, pytest]

# 2. build the venv in the worktree: the editable install then points at the worktree (about 6 s for the small package)
args: [--prepare, "python3 -m venv .venv && .venv/bin/pip install -q -e . pytest", --, .venv/bin/python, -m, pytest]
```

For a large dependency set, cache the venv by the hash of the lock file outside the repository, install only the third-party dependencies into it and add the project with `PYTHONPATH=src`. The first run of the small package took 5 s, the next 1 s:

```sh
# --prepare (GATE_VENV_CACHE is a directory of your choice)
h=$(git hash-object requirements.txt); v="$GATE_VENV_CACHE/$h"
[ -x "$v/bin/python" ] || { python3 -m venv "$v.tmp" && "$v.tmp/bin/pip" install -q -r requirements.txt && mv "$v.tmp" "$v"; }
# command
PYTHONPATH=src "$GATE_VENV_CACHE/$(git hash-object requirements.txt)/bin/python" -m pytest
```

Do not symlink the cached venv into the worktree from `--prepare`: that link is not one of the gate's own and shows up in the clean-tree check. Call its interpreter by path, or use `--link`.

### Running prek inside the gate: use the same prek version

If the command runs prek itself (a `make check` that starts with `prek run --all-files`), the prek that runs the hook and the prek that the command starts must be the same version. Mixing 0.5.x and 0.6.x can deadlock the push, and a 0.5.x prek started anywhere on the machine with the same prek store waits for as long as a 0.6.x prek is running.

The cause is the lock on the prek store (`<PREK_HOME>/.lock`, by default `~/.cache/prek/.lock`). Read from the source of [j178/prek](https://github.com/j178/prek) at the tags `v0.5.2` and `v0.6.1`:

| prek | what it holds on `.lock` | where |
|---|---|---|
| 0.5.x | an **exclusive** lock; in `prek run` only while it clones hook repositories and builds hook environments; released before the hook runs (`prek install`, `list`, `exec` and `cache gc` take it too) | `crates/prek/src/store.rs:290` (`lock_async`), `cli/run/run.rs:137` and `:368` |
| 0.6.x | a **shared** lock for the whole life of the process; the exclusive step moved to `.write.lock`, which is released before a hook runs | `main.rs:237` (`Store::open`), `store.rs:101` (`acquire_shared`), `store.rs:170` (`write_lock`), `cli/run/run.rs:170` and `:483`; the doc comment on `write_lock` says the guard is dropped before a hook runs "so a nested `prek run` can acquire it" |

Two prek processes of the same version therefore only wait for each other while one clones or installs. A 0.5.x prek needs the exclusive lock and a 0.6.x prek holds a shared one for as long as it runs, so they exclude each other: a 0.6.x prek runs your gate (minutes) and a 0.5.x prek with the same store starts, in another repository or inside the gate, and the 0.5.x prek waits until the 0.6.x one exits. If the 0.5.x prek is the one the gate's own command started, the two wait for each other and nothing ever finishes: the push hangs until `--timeout` kills the process group.

Measured with prek 0.5.2 and 0.6.1, each case with its own `PREK_HOME` (repository A pushes with a gate that sleeps 60 s; repository B acts 15 s later):

| | A 0.5.2, B 0.5.2 | A 0.6.1, B 0.6.1 | A 0.5.2, B 0.6.1 | A 0.6.1, B 0.5.2 |
|---|---|---|---|---|
| B commits, hooks and environments installed | 0 s | 0 s | 0 s | 45 s |
| B commits, needs a new hook environment | 2 s | 1 s | 2 s | 46 s |
| B pushes with its own gate | 1 s | 0 s | 0 s | 45 s |

| the gate's command runs `prek run --all-files` | environments installed | not installed |
|---|---|---|
| outer 0.5.2, inner 0.5.2 | 6 s | 7 s |
| outer 0.6.1, inner 0.6.1 | 6 s | 7 s |
| outer 0.5.2, inner 0.6.1 | 5 s | 7 s |
| outer 0.6.1, inner 0.5.2 | deadlock, killed after 170 s | deadlock, killed after 170 s |

What it looks like: a push that prints the `pre-push-gate: running ...` line and then nothing until the timeout, with no process under the command making progress. Look for `Waiting to acquire lock resource="store"` in prek's log (`prek.log` in the store directory), and for two prek processes with the same `.lock` open (`lsof <store>/.lock`).

The fix is to pin one prek version for the machine and every repository on it: the version that runs the hooks (a global hook dispatcher, `prek install`) and the version that a `make check` or a `--prepare` command starts. The gate cannot check this for you: it does not know which prek your command will start (a repository may resolve its own pinned binary), and prek does not tell hooks its version or path, so a guard in the gate would have to guess. If you cannot align the versions, give the command its own store, for example `env PREK_HOME=$HOME/.cache/prek-gate make gate`: that removes the deadlock, at the price of a second set of hook environments (a cold first run), but a 0.5.x prek outside the gate still waits for a running 0.6.x one.

### Helpers for your suites

The gate's two helpers are in `pre-push-gate/lib/`: `clean-git-env.sh` (source it to unset the repository variables) and `run-timeout.sh` (`run_timeout SECONDS COMMAND...`, a `timeout(1)` replacement that kills the process group, status 124 on timeout). During a run `$PRE_PUSH_GATE_LIB` is the directory that holds them, and `$PRE_PUSH_GATE_COMMIT` is the commit under test. A suite that is also run by hand should not depend on those variables, so copy the two files into your repository (they are small and self-contained) rather than sourcing them from the hook cache, whose path changes with every `rev`.

### Tests

`pre-push-gate/tests/run-all.sh` runs every suite: the hook with real pushes, the options, a matrix of git configuration settings that must not matter, the timeout helper, the git environment helper, and one pass through a real prek (hook source at a `file://` rev, victim repository pushed from a linked worktree, victim's branches, tags and config compared before and after). CI runs it on Ubuntu and macOS, under the system bash.

### Prior art

Checked 2026-12-15 against their READMEs; none of them, as far as those say, combines a standalone pre-commit hook, a throwaway worktree of the pushed commit and a memory keyed on the tree and the command.

- [jj-hooks](https://github.com/mattwilkinsonn/jj-hooks) runs pre-commit, prek, lefthook or hk hooks in an ephemeral detached worktree of the target commit before `jj git push`. It replaces the push command of jj; it is not a hook for git's own `git push`.
- [worktrunk](https://github.com/max-sixty/worktrunk) manages git worktrees and has hooks on creating and merging them (create, pre-merge, post-merge); it is not a push hook.
- [git-test](https://github.com/spotify/git-test) (archived) runs a command on each distinct tree of a revision list and caches the result by tree and command. It is a command you run, not a hook, and I did not check where it runs the command.
- [markgate](https://github.com/go-to-k/markgate) caches a pass/fail verdict for hook managers so that a check that already passed is not run again.

## Versions and Dependabot

The repository is versioned as a whole, with tags `vX.Y.Z` made by release-please (`.github/workflows/release-please.yml`, weekly and on demand). A release PR only bumps the version when it is merged. `bump-minor-pre-major` keeps the version below 1.0: a breaking change (`!` or `BREAKING CHANGE`) bumps the minor, and 1.0 only comes with an explicit `Release-As: 1.0.0` footer.

A repository that uses these actions gets a `.github/dependabot.yml` with `package-ecosystem: "github-actions"`, so that the SHA pin is bumped by a pull request when a new tag appears.

```yaml
version: 2
updates:
  - package-ecosystem: "github-actions"
    directory: "/"
    # target-branch: "development"  # only if PRs do not go to the default branch
    schedule:
      interval: "weekly"
    commit-message:
      prefix: "ci"
      include: "scope"
```

The `commit-message` block makes the PR title `ci(deps): bump …`, which is the commit subject after a squash merge, so the history stays Conventional Commits for release-please. Dependabot reads the file from the default branch only.

Prior art (2026-12-09): Dependabot opens no update for a bare SHA pin when the action repository has no version tags. In dependabot-core, `github_actions/lib/dependabot/github_actions/update_checker.rb`, `latest_commit_sha` returns nil when `finder.latest_version_tag` is nil. A tag counts as a version when it matches `\A(?:.*/)?v?[0-9]` (`version.rb`), so `v0.1.0` and `apt-cached/v0.1.0` work, `apt-cached-v1` does not. GitHub's page "Keeping your actions up to date with Dependabot" does not cover SHA pins.
