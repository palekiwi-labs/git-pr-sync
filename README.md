# git-pr-sync

Shell utilities that synchronize GitHub pull-request metadata into native
Git config, plus fast offline readers. Designed for `post-checkout`,
`post-merge`, and `post-rewrite` hooks; every writer path is safe to run
unattended and exits `0` on expected failure.

## Git config storage contract

This repository defines an open storage contract in local repository Git
config:

- `branch.<branch>.base`: Persistent comparison base for the branch (e.g.
  `master`, `main`). This can be set locally before a PR exists; when a PR is
  found, its target branch becomes authoritative.
- `branch.<branch>.pr`: Optional PR number (e.g. `123`).
- `branch.<branch>.behindBase`: Set to `"true"` when the configured base
  requires integration into the current branch; unset otherwise.
- `branch.<branch>.behindDefault`: Set to `"true"` when the repository's
  default branch requires integration into the current branch; unset
  otherwise.

Because configuration is stored in `.git/config`, metadata is natively shared
across all Git worktrees and retained across branch checkouts.

## Scripts

- `git-pr-sync`: Writer script that syncs GitHub PR metadata via `gh` CLI.
  Designed for `post-checkout` / `post-merge` hooks; preserves cached state on
  network or authentication failures, retains a configured base when no PR
  exists, refreshes branch drift state, and safely exits with code 0.
  `git-pr-sync --offline` makes no network call: it skips the fetch and
  `gh`, and only recomputes `behindBase` and `behindDefault` against the
  existing remote-tracking refs (about 10 ms). Cached flags are kept when a
  ref is missing.
- `get-pr-base`: Pure offline reader (<5ms) resolving base branch via Git
  config (`branch.<branch>.base`), `origin/HEAD`, and local ref heuristics.
- `get-pr-number`: Pure offline reader (<5ms) returning `branch.<branch>.pr`.

## Hook wiring

```sh
# .git/hooks/post-checkout
command -v git-pr-sync >/dev/null 2>&1 && git-pr-sync

# .git/hooks/post-merge, post-rewrite
command -v git-pr-sync >/dev/null 2>&1 && git-pr-sync --offline
```

Checkout is where the PR for the branch can change, so it syncs online.
A merge or rewrite keeps the same branch, so the offline recompute is enough
and avoids two GitHub round trips per merge.

A manual base can be set without a PR:

```sh
git config branch."$(git branch --show-current)".base master
```

When GitHub later reports a PR for the branch, its target branch replaces the
manual base while the PR is open.

## Installation

Nix (flake):

```sh
nix run github:palekiwi-labs/git-pr-sync        # git-pr-sync only
nix build github:palekiwi-labs/git-pr-sync#git-scripts  # all three scripts
```

Packages: `git-pr-sync` (writer only), `git-scripts` (writer + both readers),
`default` (= `git-pr-sync`). Runtime dependencies (`git`, `gh`, `jq`,
`coreutils`) are wrapped into the binaries.

## Development

Run the shell integration suite (self-contained; `gh` is mocked):

```sh
bash tests/test_pr_scripts.sh
```

Or via Nix, as part of `nix flake check`.
