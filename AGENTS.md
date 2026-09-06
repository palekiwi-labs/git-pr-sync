# Agents: git-pr-sync

Bash utilities that sync GitHub PR metadata into native Git config. Extracted
from `palekiwi-labs/cue` (scripts history preserved); this is now the canonical
home of the script bundle and its packaging.

## Invariants

- The Git config keys documented in README.md (`branch.<branch>.base`, `.pr`,
  `.behindBase`, `.behindDefault`) are an open contract consumed by
  `palekiwi/nix-config` (tmux status, shell aliases, git hooks) and the cast
  devshell. Renaming or resemantic-ing a key is a breaking change: bump and
  coordinate consumers in the same change.
- `get-pr-base` and `get-pr-number` must stay pure offline readers: no `gh`,
  no network, fast (<5ms). Only `git-pr-sync` talks to GitHub, and it must
  always exit 0 on expected failure (missing `gh`, auth errors, no network).
- A definitive no-PR answer unsets `branch.<branch>.pr` but retains
  `branch.<branch>.base`; GitHub's `baseRefName` is authoritative only while a
  PR exists.

## Workflow

- Plain Bash, no build step. Keep scripts POSIX-tool compatible (git, gh, jq,
  coreutils).
- Before committing script changes run: `bash tests/test_pr_scripts.sh`
  (self-contained; mocks `gh`). `nix flake check` wires the same suite.
- Packaging lives in `flake.nix`: packages `git-pr-sync`, `git-scripts`,
  `default`. Update `palekiwi/nix-config` and the cast devshell when package
  names change.
- Conventional commits (`feat:`, `fix:`, `refactor:`, `test:`, `docs:`).
