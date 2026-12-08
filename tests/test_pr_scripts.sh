#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SYNC_BIN="$SCRIPT_DIR/git-pr-sync"
BASE_BIN="$SCRIPT_DIR/get-pr-base"
NUM_BIN="$SCRIPT_DIR/get-pr-number"

TEMP_ROOT=$(mktemp -d /tmp/pr-scripts-test-XXXXXX)
trap 'rm -rf "$TEMP_ROOT"' EXIT

echo "Running git PR scripts tests in $TEMP_ROOT..."

# Setup fake bin directory for mocking `gh`
MOCK_BIN="$TEMP_ROOT/mock_bin"
mkdir -p "$MOCK_BIN"
export PATH="$MOCK_BIN:$PATH"

# Setup a test git repo
REPO_DIR="$TEMP_ROOT/repo"
mkdir -p "$REPO_DIR"
cd "$REPO_DIR"
git init -b master
git config user.name "Test User"
git config user.email "test@example.com"
echo "initial" > file.txt
git add file.txt
git commit -m "initial commit"

# Setup fake origin remote
ORIGIN_DIR="$TEMP_ROOT/origin"
git clone --bare "$REPO_DIR" "$ORIGIN_DIR"
git remote add origin "$ORIGIN_DIR"
git fetch origin

# Create a feature branch
git checkout -b feature/test-branch
echo "feature work" >> file.txt
git commit -am "feature commit"

# --------------------------------------------------------------------------
# Test 1: Case 1 - PR Found & Authenticated
# --------------------------------------------------------------------------
cat << 'EOF' > "$MOCK_BIN/gh"
#!/usr/bin/env bash
if [ "$1" = "pr" ] && [ "$2" = "view" ]; then
  echo "42"
  echo "master"
  exit 0
fi
exit 1
EOF
chmod +x "$MOCK_BIN/gh"

"$SYNC_BIN"

# Verify config values
[ "$(git config "branch.feature/test-branch.base")" = "master" ] || { echo "FAIL: base not set to master"; exit 1; }
[ "$(git config "branch.feature/test-branch.pr")" = "42" ] || { echo "FAIL: pr not set to 42"; exit 1; }
# origin/master is not ahead yet (behindBase should be unset)
if git config "branch.feature/test-branch.behindBase" 2>/dev/null; then
  echo "FAIL: behindBase should not be set"
  exit 1
fi

# Verify readers
[ "$("$BASE_BIN")" = "master" ] || { echo "FAIL: get-pr-base failed"; exit 1; }
[ "$("$BASE_BIN" "feature/test-branch")" = "master" ] || { echo "FAIL: get-pr-base with arg failed"; exit 1; }
[ "$("$NUM_BIN")" = "42" ] || { echo "FAIL: get-pr-number failed"; exit 1; }
[ "$("$NUM_BIN" "feature/test-branch")" = "42" ] || { echo "FAIL: get-pr-number with arg failed"; exit 1; }

echo "PASS: Test 1 (PR Found)"

# --------------------------------------------------------------------------
# Test 2: Case 1 with Base Ahead
# --------------------------------------------------------------------------
# Push a new commit to origin/master via another clone
CLONE_DIR="$TEMP_ROOT/clone"
git clone "$ORIGIN_DIR" "$CLONE_DIR"
cd "$CLONE_DIR"
git config user.name "Test User"
git config user.email "test@example.com"
echo "upstream change" >> upstream.txt
git add upstream.txt
git commit -m "upstream commit on master"
git push origin master

cd "$REPO_DIR"
"$SYNC_BIN"

[ "$(git config "branch.feature/test-branch.behindBase")" = "true" ] || { echo "FAIL: behindBase should be true"; exit 1; }

echo "PASS: Test 2 (Base Ahead Detection)"

# --------------------------------------------------------------------------
# Test 2b: Default-Branch Drift (behindDefault set)
# --------------------------------------------------------------------------
[ "$(git config "branch.feature/test-branch.behindDefault")" = "true" ] || { echo "FAIL: behindDefault should be true"; exit 1; }

echo "PASS: Test 2b (Default-Branch Drift)"

# --------------------------------------------------------------------------
# Test 3: Case 3 & 4 - Auth Missing or Network Offline (Preserve Cache)
# --------------------------------------------------------------------------
# Advance origin/master again: drift must still refresh while gh is failing
cd "$CLONE_DIR"
echo "upstream change 2" >> upstream.txt
git commit -am "second upstream commit on master" >/dev/null
git push origin master >/dev/null 2>&1

cd "$REPO_DIR"
# Simulate auth failure
cat << 'EOF' > "$MOCK_BIN/gh"
#!/usr/bin/env bash
echo "To authenticate, run: gh auth login" >&2
exit 1
EOF

"$SYNC_BIN"
# Config must still be preserved!
[ "$(git config "branch.feature/test-branch.base")" = "master" ] || { echo "FAIL: auth failure cleared base"; exit 1; }
[ "$(git config "branch.feature/test-branch.pr")" = "42" ] || { echo "FAIL: auth failure cleared pr"; exit 1; }
[ "$(git config "branch.feature/test-branch.behindBase")" = "true" ] || { echo "FAIL: auth failure cleared behindBase"; exit 1; }

# Simulate network timeout
cat << 'EOF' > "$MOCK_BIN/gh"
#!/usr/bin/env bash
echo "could not resolve host: github.com" >&2
exit 1
EOF

"$SYNC_BIN"
# Config must still be preserved!
[ "$(git config "branch.feature/test-branch.base")" = "master" ] || { echo "FAIL: network failure cleared base"; exit 1; }
[ "$(git config "branch.feature/test-branch.pr")" = "42" ] || { echo "FAIL: network failure cleared pr"; exit 1; }
[ "$(git config "branch.feature/test-branch.behindDefault")" = "true" ] || { echo "FAIL: behindDefault should be true while gh is offline"; exit 1; }

echo "PASS: Test 3 (Preserve on Auth / Network Failure)"

# --------------------------------------------------------------------------
# Test 4: Case 2 - Definitely No PR
# --------------------------------------------------------------------------
cat << 'EOF' > "$MOCK_BIN/gh"
#!/usr/bin/env bash
echo 'no pull requests found for branch "feature/test-branch"' >&2
exit 1
EOF

"$SYNC_BIN"
# The base is branch intent and must survive without a PR.
[ "$(git config "branch.feature/test-branch.base")" = "master" ] || { echo "FAIL: no-PR sync cleared base"; exit 1; }
if git config "branch.feature/test-branch.pr" 2>/dev/null; then
  echo "FAIL: pr should be cleared"
  exit 1
fi
[ "$(git config "branch.feature/test-branch.behindBase")" = "true" ] || { echo "FAIL: behindBase should refresh for retained base"; exit 1; }
# behindDefault is managed by the drift phase and must survive the clear
[ "$(git config "branch.feature/test-branch.behindDefault")" = "true" ] || { echo "FAIL: behindDefault should survive no-PR clear"; exit 1; }

# get-pr-number should exit 1
if "$NUM_BIN" 2>/dev/null; then
  echo "FAIL: get-pr-number should exit 1 when not configured"
  exit 1
fi

echo "PASS: Test 4 (Base Preserved Without PR)"

# --------------------------------------------------------------------------
# Test 4a: No Configured Base Clears Stale Base Drift
# --------------------------------------------------------------------------
git config --unset "branch.feature/test-branch.base"
git config "branch.feature/test-branch.behindBase" "true"

"$SYNC_BIN"
if git config "branch.feature/test-branch.behindBase" 2>/dev/null; then
  echo "FAIL: behindBase should be cleared when no base is configured"
  exit 1
fi

echo "PASS: Test 4a (No Base Clears Stale Base Drift)"

# --------------------------------------------------------------------------
# Test 4b: Drift Cleared When Branch Catches Up
# --------------------------------------------------------------------------
git merge origin/master --no-edit >/dev/null 2>&1
"$SYNC_BIN"
if git config "branch.feature/test-branch.behindDefault" 2>/dev/null; then
  echo "FAIL: behindDefault should be unset after catching up"
  exit 1
fi

echo "PASS: Test 4b (Drift Cleared on Catch-Up)"

# --------------------------------------------------------------------------
# Test 4c: Unrelated History (Orphan Branch) Is Not "Behind"
# --------------------------------------------------------------------------
git checkout --orphan orphan-test >/dev/null 2>&1
git rm -rfq . >/dev/null 2>&1 || true
echo "orphan" > orphan.txt
git add orphan.txt
git commit -m "orphan root" >/dev/null
"$SYNC_BIN"
if git config "branch.orphan-test.behindDefault" 2>/dev/null; then
  echo "FAIL: behindDefault must not be set on unrelated history"
  exit 1
fi

git checkout feature/test-branch >/dev/null 2>&1

echo "PASS: Test 4c (Unrelated History Not Behind)"

# --------------------------------------------------------------------------
# Test 5: Reader Fallback Hierarchy
# --------------------------------------------------------------------------
# When branch.<name>.base is unset:
# Check origin/HEAD fallback
git symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/master
[ "$("$BASE_BIN")" = "master" ] || { echo "FAIL: get-pr-base origin/HEAD fallback failed"; exit 1; }

# Remove origin/HEAD
git update-ref -d refs/remotes/origin/HEAD
# Should fallback to master / main refs
[ "$("$BASE_BIN")" = "master" ] || { echo "FAIL: get-pr-base refs fallback failed"; exit 1; }

echo "PASS: Test 5 (Reader Fallback Hierarchy)"

# --------------------------------------------------------------------------
# Test 6: Hook Safety (Exit 0 always)
# --------------------------------------------------------------------------
# Broken gh command that crashes
cat << 'EOF' > "$MOCK_BIN/gh"
#!/usr/bin/env bash
kill -9 $$
EOF

set +e
"$SYNC_BIN"
status=$?
set -e
[ "$status" -eq 0 ] || { echo "FAIL: git-pr-sync did not exit 0 on crash"; exit 1; }

echo "PASS: Test 6 (Hook Safety)"

# --------------------------------------------------------------------------
# Test 7: Quiet Flag (-q / --quiet)
# --------------------------------------------------------------------------
# Make origin/master advance so there is drift to report
cd "$CLONE_DIR"
echo "upstream change 3" >> upstream.txt
git commit -am "third upstream commit on master" >/dev/null
git push origin master >/dev/null 2>&1

cd "$REPO_DIR"
out_normal=$("$SYNC_BIN" 2>&1 || true)
[ -n "$out_normal" ] || { echo "FAIL: normal run should produce output on drift"; exit 1; }

out_quiet=$("$SYNC_BIN" -q 2>&1 || true)
[ -z "$out_quiet" ] || { echo "FAIL: -q should suppress all output, got: $out_quiet"; exit 1; }

out_quiet_long=$("$SYNC_BIN" --quiet 2>&1 || true)
[ -z "$out_quiet_long" ] || { echo "FAIL: --quiet should suppress all output, got: $out_quiet_long"; exit 1; }

echo "PASS: Test 7 (Quiet Mode)"

# --------------------------------------------------------------------------
# Test 8: Missing gh Command Refreshes Cached Drift
# --------------------------------------------------------------------------
# Re-establish cached base
git config "branch.feature/test-branch.base" "master"
git config "branch.feature/test-branch.pr" "42"
git config --unset "branch.feature/test-branch.behindBase" 2>/dev/null || true
git config --unset "branch.feature/test-branch.behindDefault" 2>/dev/null || true

# Remove gh from PATH
rm -f "$MOCK_BIN/gh"
SAVED_PATH="$PATH"
export PATH="${PATH//"$MOCK_BIN:"/}"

"$SYNC_BIN" -q

[ "$(git config "branch.feature/test-branch.behindBase")" = "true" ] || { echo "FAIL: missing gh should still refresh cached behindBase"; exit 1; }
[ "$(git config "branch.feature/test-branch.behindDefault")" = "true" ] || { echo "FAIL: missing gh should still refresh behindDefault"; exit 1; }
[ "$(git config "branch.feature/test-branch.base")" = "master" ] || { echo "FAIL: base branch should still be master"; exit 1; }

export PATH="$SAVED_PATH"

echo "PASS: Test 8 (Missing gh Tool Refreshes Cached Drift)"

# --------------------------------------------------------------------------
# Test 9: Help Flag (-h / --help)
# --------------------------------------------------------------------------
out_help=$("$SYNC_BIN" --help 2>&1)
status=$?
[ "$status" -eq 0 ] || { echo "FAIL: --help should exit 0, got $status"; exit 1; }
echo "$out_help" | grep -q "Usage: git-pr-sync" || { echo "FAIL: --help should print usage, got: $out_help"; exit 1; }
echo "$out_help" | grep -q -- "--quiet" || { echo "FAIL: --help should document --quiet"; exit 1; }
# Help must not perform a sync run: cached state from Test 8 is preserved.
[ "$(git config "branch.feature/test-branch.base")" = "master" ] || { echo "FAIL: --help must not trigger a sync run"; exit 1; }

out_help_short=$("$SYNC_BIN" -h 2>&1)
[ "$?" -eq 0 ] || { echo "FAIL: -h should exit 0"; exit 1; }
[ -n "$out_help_short" ] || { echo "FAIL: -h should print usage"; exit 1; }

echo "PASS: Test 9 (Help Flag)"

# --------------------------------------------------------------------------
# Test 10: Offline Mode (no network, drift recomputed from existing refs)
# --------------------------------------------------------------------------
cd "$REPO_DIR"
git fetch origin --quiet
git config "branch.feature/test-branch.base" "master"
git config "branch.feature/test-branch.pr" "42"
git config --unset "branch.feature/test-branch.behindBase" 2>/dev/null || true
git config --unset "branch.feature/test-branch.behindDefault" 2>/dev/null || true

cat << 'EOF' > "$MOCK_BIN/gh"
#!/usr/bin/env bash
echo "FAIL: gh must not run in offline mode" >&2
touch "$TEMP_ROOT/gh-called"
exit 1
EOF
chmod +x "$MOCK_BIN/gh"
cat << 'EOF' > "$MOCK_BIN/git"
#!/usr/bin/env bash
for a in "$@"; do
  case "$a" in
    fetch|remote) touch "$TEMP_ROOT/network-git-called" ;;
  esac
done
exec "$REAL_GIT" "$@"
EOF
chmod +x "$MOCK_BIN/git"
export REAL_GIT="$(PATH="${PATH#"$MOCK_BIN:"}" command -v git)"
export TEMP_ROOT

out_offline=$("$SYNC_BIN" --offline 2>&1)
[ ! -e "$TEMP_ROOT/gh-called" ] || { echo "FAIL: offline run called gh"; exit 1; }
[ ! -e "$TEMP_ROOT/network-git-called" ] || { echo "FAIL: offline run called git fetch or remote"; exit 1; }
[ "$(git config "branch.feature/test-branch.behindBase")" = "true" ] || { echo "FAIL: offline should set behindBase from existing refs"; exit 1; }
[ "$(git config "branch.feature/test-branch.behindDefault")" = "true" ] || { echo "FAIL: offline should set behindDefault from existing refs"; exit 1; }
[ "$(git config "branch.feature/test-branch.pr")" = "42" ] || { echo "FAIL: offline must keep the cached pr"; exit 1; }
[ "$(git config "branch.feature/test-branch.base")" = "master" ] || { echo "FAIL: offline must keep the cached base"; exit 1; }
echo "$out_offline" | grep -q "Cleared PR info" && { echo "FAIL: offline must not clear PR info"; exit 1; }

out_offline_quiet=$("$SYNC_BIN" --offline -q 2>&1)
[ -z "$out_offline_quiet" ] || { echo "FAIL: --offline -q should be silent, got: $out_offline_quiet"; exit 1; }

git merge origin/master --no-edit >/dev/null 2>&1
"$SYNC_BIN" --offline
if git config "branch.feature/test-branch.behindBase" 2>/dev/null; then
  echo "FAIL: offline should clear behindBase after catching up"
  exit 1
fi
if git config "branch.feature/test-branch.behindDefault" 2>/dev/null; then
  echo "FAIL: offline should clear behindDefault after catching up"
  exit 1
fi

git config "branch.feature/test-branch.behindBase" "true"
git config "branch.feature/test-branch.base" "no-such-base"
"$SYNC_BIN" --offline
[ "$(git config "branch.feature/test-branch.behindBase")" = "true" ] || { echo "FAIL: offline must keep cached behindBase when the base ref is missing"; exit 1; }
git config "branch.feature/test-branch.base" "master"
git config --unset "branch.feature/test-branch.behindBase" 2>/dev/null || true

rm -f "$MOCK_BIN/git" "$MOCK_BIN/gh"

echo "PASS: Test 10 (Offline Mode)"

echo "ALL TESTS PASSED SUCCESSFULLY!"
