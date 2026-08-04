#!/usr/bin/env bats
#
# The shell wrapper is the only thing that PREVENTS a bare `codex login` from
# writing through the active symlink and overwriting another account. Everything
# else in this project can only detect it afterwards, so its behaviour is worth
# pinning down.

load helper

setup() {
  setup_env
  SNIPPET="$REPO_ROOT/shell/codex-accounts.sh"
  export SNIPPET
  stub_codex 0
}

# Run a command with the wrapper sourced, as an interactive shell would have it.
wrapped() {
  bash -c "set +e; . '$SNIPPET'; $*" 2>&1
}

@test "codex login is intercepted once a store exists" {
  mkdir -p "$CODEX_ACCOUNTS_DIR/personal"
  run wrapped "codex login; echo EXIT=\$?"
  [[ "$output" == *"managed by codex-accounts"* ]]
  [[ "$output" == *"codex-switch login <name>"* ]]
  [[ "$output" == *"EXIT=1"* ]]
  # The real codex must not have run.
  [[ "$output" != *"stub-codex"* ]]
}

@test "codex logout is intercepted" {
  mkdir -p "$CODEX_ACCOUNTS_DIR/personal"
  run wrapped "codex logout; echo EXIT=\$?"
  [[ "$output" == *"managed by codex-accounts"* ]]
  [[ "$output" == *"relogin"* ]]
  [[ "$output" == *"EXIT=1"* ]]
  [[ "$output" != *"stub-codex"* ]]
}

@test "codex login status is allowed - it only reads" {
  mkdir -p "$CODEX_ACCOUNTS_DIR/personal"
  run wrapped "codex login status"
  [[ "$output" != *"managed by codex-accounts"* ]]
}

@test "other subcommands pass straight through" {
  mkdir -p "$CODEX_ACCOUNTS_DIR/personal"
  run wrapped "codex exec 'hello'"
  [[ "$output" == *"stub-codex exec hello"* ]]
}

@test "a bare codex with no arguments passes through" {
  mkdir -p "$CODEX_ACCOUNTS_DIR/personal"
  run wrapped "codex"
  [[ "$output" != *"managed by codex-accounts"* ]]
}

@test "with no store the wrapper stays out of the way" {
  # A machine that does not use the manager must behave like plain Codex.
  rm -rf "$CODEX_ACCOUNTS_DIR"
  run wrapped "codex login"
  [[ "$output" != *"managed by codex-accounts"* ]]
  [[ "$output" == *"stub-codex login"* ]]
}

@test "the documented bypass works" {
  mkdir -p "$CODEX_ACCOUNTS_DIR/personal"
  run wrapped "command codex login"
  [[ "$output" == *"stub-codex login"* ]]
  [[ "$output" != *"managed by codex-accounts"* ]]
}

@test "the snippet is safe to source twice" {
  mkdir -p "$CODEX_ACCOUNTS_DIR/personal"
  run wrapped ". '$SNIPPET'; codex exec ok"
  [[ "$output" == *"stub-codex exec ok"* ]]
}
