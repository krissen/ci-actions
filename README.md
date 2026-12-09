# ci-actions

Shared GitHub Actions for my repositories.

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
