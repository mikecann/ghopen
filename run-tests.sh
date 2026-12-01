#!/usr/bin/env bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GHOPEN_SCRIPT="$SCRIPT_DIR/ghopen"

TEST_ROOT=""
RUN_OUTPUT=""
RUN_STATUS=0

cleanup() {
  if [ -n "$TEST_ROOT" ] && [ -d "$TEST_ROOT" ]; then
    rm -rf "$TEST_ROOT"
  fi
}

trap cleanup EXIT

fail() {
  echo "FAIL: $1" >&2
  exit 1
}

assert_eq() {
  local actual="$1"
  local expected="$2"
  local message="$3"

  if [ "$actual" = "$expected" ]; then
    return 0
  fi

  fail "$message. Expected '$expected' but got '$actual'."
}

assert_contains() {
  local haystack="$1"
  local needle="$2"
  local message="$3"

  if [[ "$haystack" == *"$needle"* ]]; then
    return 0
  fi

  fail "$message. Missing '$needle' in: $haystack"
}

create_fake_git() {
  cat >"$TEST_ROOT/bin/git" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

case "$*" in
  "rev-parse --git-dir")
    if [ "${TEST_GIT_REPO:-1}" = "1" ]; then
      exit 0
    fi

    exit 1
    ;;
  "remote get-url origin")
    if [ -n "${TEST_REMOTE_URL:-}" ]; then
      printf '%s\n' "$TEST_REMOTE_URL"
      exit 0
    fi

    exit 1
    ;;
  *)
    echo "unexpected git args: $*" >&2
    exit 99
    ;;
esac
EOF
  chmod +x "$TEST_ROOT/bin/git"
}

create_fake_gh() {
  cat >"$TEST_ROOT/bin/gh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

printf 'gh:%s\n' "$*" >>"$TEST_LOG"

case "$*" in
  "pr view --web")
    exit "${TEST_GH_PR_EXIT:-0}"
    ;;
  "browse")
    exit "${TEST_GH_BROWSE_EXIT:-0}"
    ;;
  *)
    echo "unexpected gh args: $*" >&2
    exit 98
    ;;
esac
EOF
  chmod +x "$TEST_ROOT/bin/gh"
}

create_fake_open() {
  cat >"$TEST_ROOT/bin/open" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf 'open:%s\n' "$*" >>"$TEST_LOG"
EOF
  chmod +x "$TEST_ROOT/bin/open"
}

# Real gh on PATH breaks tests that expect URL + open fallback; stub it unless a test replaces this file.
create_fake_gh_disabled() {
  cat >"$TEST_ROOT/bin/gh" <<'EOF'
#!/usr/bin/env bash
exit 1
EOF
  chmod +x "$TEST_ROOT/bin/gh"
}

setup_test_root() {
  TEST_ROOT="$(mktemp -d)"
  mkdir -p "$TEST_ROOT/bin" "$TEST_ROOT/repo"
  create_fake_git
  create_fake_open
  create_fake_gh_disabled
}

run_ghopen() {
  local repo_dir="$1"
  shift

  set +e
  RUN_OUTPUT="$(
    cd "$repo_dir" &&
      env -u GHOPEN_OPEN_COMMAND PATH="$TEST_ROOT/bin:$PATH" "$@" "$GHOPEN_SCRIPT" 2>&1
  )"
  RUN_STATUS=$?
  set -e
}

test_errors_outside_git_repo() {
  setup_test_root
  run_ghopen "$TEST_ROOT/repo" TEST_GIT_REPO=0 TEST_LOG="$TEST_ROOT/log.txt"

  assert_eq "$RUN_STATUS" "1" "outside repo should fail"
  assert_contains "$RUN_OUTPUT" "Not a git repository." "outside repo message"
}

test_opens_pr_with_gh() {
  setup_test_root
  create_fake_gh
  run_ghopen \
    "$TEST_ROOT/repo" \
    TEST_LOG="$TEST_ROOT/log.txt" \
    TEST_GH_PR_EXIT=0

  assert_eq "$RUN_STATUS" "0" "gh PR path should succeed"
  assert_contains "$(cat "$TEST_ROOT/log.txt")" "gh:pr view --web" "should try gh pr view"
}

test_falls_back_to_gh_browse() {
  setup_test_root
  create_fake_gh
  run_ghopen \
    "$TEST_ROOT/repo" \
    TEST_LOG="$TEST_ROOT/log.txt" \
    TEST_GH_PR_EXIT=1 \
    TEST_GH_BROWSE_EXIT=0

  assert_eq "$RUN_STATUS" "0" "gh browse fallback should succeed"
  assert_contains "$(cat "$TEST_ROOT/log.txt")" "gh:browse" "should call gh browse"
}

test_falls_back_to_open_without_gh() {
  setup_test_root
  run_ghopen \
    "$TEST_ROOT/repo" \
    TEST_LOG="$TEST_ROOT/log.txt" \
    TEST_REMOTE_URL="git@github.com:mike/repo.git"

  assert_eq "$RUN_STATUS" "0" "manual remote fallback should succeed"
  assert_contains "$(cat "$TEST_ROOT/log.txt")" "open:https://github.com/mike/repo" "should open parsed GitHub URL"
}

test_rejects_non_github_remote() {
  setup_test_root
  run_ghopen \
    "$TEST_ROOT/repo" \
    TEST_LOG="$TEST_ROOT/log.txt" \
    TEST_REMOTE_URL="git@gitlab.com:mike/repo.git"

  assert_eq "$RUN_STATUS" "1" "non GitHub remote should fail"
  assert_contains "$RUN_OUTPUT" "Not a GitHub remote" "non GitHub remote message"
}

test_strips_credentials_from_https_remote() {
  setup_test_root
  run_ghopen \
    "$TEST_ROOT/repo" \
    TEST_LOG="$TEST_ROOT/log.txt" \
    TEST_REMOTE_URL="https://x-access-token:ghp_secret123@github.com/mike/repo.git"

  assert_eq "$RUN_STATUS" "0" "credential remote should open"
  assert_contains "$(cat "$TEST_ROOT/log.txt")" "open:https://github.com/mike/repo" "should open the repo without credentials"
}

test_never_prints_credentials_from_a_remote() {
  setup_test_root
  run_ghopen \
    "$TEST_ROOT/repo" \
    TEST_LOG="$TEST_ROOT/log.txt" \
    TEST_REMOTE_URL="https://user:ghp_secret123@gitlab.com/mike/repo.git"

  assert_eq "$RUN_STATUS" "1" "non GitHub remote should fail"
  case "$RUN_OUTPUT" in
    *ghp_secret123*) fail "printed the remote's credential: $RUN_OUTPUT" ;;
  esac
}

test_never_prints_credentials_in_other_remote_shapes() {
  local remote
  for remote in \
    "https://mike@example.com:ghp_secret123@gitlab.com/mike/repo.git" \
    "HTTPS://user:ghp_secret123@gitlab.com/mike/repo.git" \
    "ssh://user:ghp_secret123@gitlab.com/mike/repo.git" \
    "user:ghp_secret123@gitlab.com:mike/repo.git" \
    "user:p@ghp_secret123@gitlab.com:mike/repo.git" \
    "alice@corp.com:ghp_secret123@gitlab.com:mike/repo.git" \
    "https://git@corp.com:ghp_secret123@gitlab.com/org/repo"; do
    setup_test_root
    run_ghopen "$TEST_ROOT/repo" TEST_LOG="$TEST_ROOT/log.txt" TEST_REMOTE_URL="$remote"
    assert_eq "$RUN_STATUS" "1" "non GitHub remote should fail: $remote"
    case "$RUN_OUTPUT" in
      *ghp_secret123*) fail "printed the remote's credential: $RUN_OUTPUT" ;;
    esac
  done
}

test_does_not_turn_a_query_into_a_github_host() {
  setup_test_root
  run_ghopen "$TEST_ROOT/repo" TEST_LOG="$TEST_ROOT/log.txt" TEST_REMOTE_URL="https://evil.example?@github.com/mike/repo.git"
  assert_eq "$RUN_STATUS" "1" "a query before @ must not become github.com"
}

test_keeps_the_ssh_git_user() {
  setup_test_root
  run_ghopen "$TEST_ROOT/repo" TEST_LOG="$TEST_ROOT/log.txt" TEST_REMOTE_URL="ssh://git@github.com/mike/repo.git"
  assert_eq "$RUN_STATUS" "0" "ssh://git@github.com remote should open"
  assert_contains "$(cat "$TEST_ROOT/log.txt")" "open:https://github.com/mike/repo" "should open the ssh remote's repo"
}

test_strips_a_git_user_from_https() {
  setup_test_root
  run_ghopen "$TEST_ROOT/repo" TEST_LOG="$TEST_ROOT/log.txt" TEST_REMOTE_URL="https://git@github.com/mike/repo"
  assert_eq "$RUN_STATUS" "0" "https://git@github.com should open"
}

# Agents try --help first; it used to open a browser tab.
test_help_prints_usage_and_opens_nothing() {
  setup_test_root
  create_fake_gh
  set +e
  RUN_OUTPUT="$(cd "$TEST_ROOT/repo" && env TEST_LOG="$TEST_ROOT/log.txt" PATH="$TEST_ROOT/bin:$PATH" "$GHOPEN_SCRIPT" --help 2>&1)"
  RUN_STATUS=$?
  set -e

  assert_eq "$RUN_STATUS" "0" "--help should succeed"
  assert_contains "$RUN_OUTPUT" "Usage: ghopen" "--help should print usage"
  assert_eq "$([ -e "$TEST_ROOT/log.txt" ] && echo opened || echo nothing)" "nothing" "--help must not open anything"
}

test_help_prints_usage_and_opens_nothing
test_errors_outside_git_repo
test_keeps_the_ssh_git_user
test_strips_a_git_user_from_https
test_strips_credentials_from_https_remote
test_never_prints_credentials_in_other_remote_shapes
test_does_not_turn_a_query_into_a_github_host
test_never_prints_credentials_from_a_remote
test_opens_pr_with_gh
test_falls_back_to_gh_browse
test_falls_back_to_open_without_gh
test_rejects_non_github_remote

echo "ghopen tests passed"
