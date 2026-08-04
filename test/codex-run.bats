#!/usr/bin/env bats
#
# codex-run behaviour. The real codex is replaced by a stub that echoes its
# arguments, so we can assert on what would have been executed.

load helper

setup() {
  setup_env
  stub_codex 0
}

@test "help is printed for -h" {
  run "$RUN" -h
  [ "$status" -eq 0 ]
  [[ "$output" == *"isolated from the others"* ]]
}

@test "no arguments prints usage and fails" {
  run "$RUN"
  [ "$status" -eq 1 ]
  [[ "$output" == *"USAGE"* ]]
}

@test "an unknown account fails with a helpful message" {
  run "$RUN" ghost
  [ "$status" -eq 1 ]
  [[ "$output" == *"no such account"* ]]
}

@test "an invalid account name is rejected" {
  run "$RUN" "../escape"
  [ "$status" -eq 1 ]
  [[ "$output" == *"invalid account name"* ]]
}

@test "an option before the account name is rejected" {
  run "$RUN" --model gpt-5
  [ "$status" -eq 1 ]
  [[ "$output" == *"account name must come first"* ]]
}

@test "it runs codex for a saved account" {
  fixture_chatgpt "$CODEX_LIVE_HOME/auth.json"
  "$SWITCH" save personal
  run "$RUN" personal
  [ "$status" -eq 0 ]
  [[ "$output" == *"stub-codex"* ]]
}

@test "arguments pass through to codex" {
  fixture_chatgpt "$CODEX_LIVE_HOME/auth.json"
  "$SWITCH" save personal
  run "$RUN" personal exec "fix the build"
  [ "$status" -eq 0 ]
  [[ "$output" == *"exec fix the build"* ]]
}

@test "CODEX_HOME is set to the account directory" {
  fixture_chatgpt "$CODEX_LIVE_HOME/auth.json"
  "$SWITCH" save personal

  # A stub that reports the environment it was handed.
  cat > "$BATS_TEST_TMPDIR/stub-bin/codex" <<'EOF'
#!/usr/bin/env bash
echo "CODEX_HOME=$CODEX_HOME"
EOF
  chmod +x "$BATS_TEST_TMPDIR/stub-bin/codex"

  run "$RUN" personal
  [ "$status" -eq 0 ]
  [[ "$output" == *"CODEX_HOME=$CODEX_ACCOUNTS_DIR/personal"* ]]
}

@test "two accounts get two different homes" {
  fixture_chatgpt "$CODEX_LIVE_HOME/auth.json"
  "$SWITCH" save personal
  rm "$CODEX_LIVE_HOME/auth.json"
  fixture_apikey "$CODEX_LIVE_HOME/auth.json"
  "$SWITCH" save work

  cat > "$BATS_TEST_TMPDIR/stub-bin/codex" <<'EOF'
#!/usr/bin/env bash
echo "$CODEX_HOME"
EOF
  chmod +x "$BATS_TEST_TMPDIR/stub-bin/codex"

  a=$("$RUN" personal)
  b=$("$RUN" work)
  [ "$a" != "$b" ]
}

@test "an unhealthy account warns but still runs, so codex can prompt for login" {
  fixture_chatgpt "$CODEX_LIVE_HOME/auth.json"
  "$SWITCH" save personal
  fixture_no_credential "$CODEX_ACCOUNTS_DIR/personal/auth.json"

  run "$RUN" personal
  [ "$status" -eq 0 ]
  [[ "$output" == *"ask you to sign in"* ]]
  [[ "$output" == *"stub-codex"* ]]
}

@test "a missing codex binary fails with an install hint" {
  fixture_chatgpt "$CODEX_LIVE_HOME/auth.json"
  "$SWITCH" save personal
  remove_codex_stub

  # Strip the real codex from PATH too, so the test is meaningful on a machine
  # where it happens to be installed.
  run env PATH="/usr/bin:/bin" "$RUN" personal
  [ "$status" -eq 1 ]
  [[ "$output" == *"not installed"* ]]
  [[ "$output" == *"brew install codex"* ]]
}

@test "--list reports an empty store" {
  run "$RUN" --list
  [ "$status" -eq 0 ]
  [[ "$output" == *"no accounts saved yet"* ]]
}

@test "--list shows saved accounts as ready" {
  fixture_chatgpt "$CODEX_LIVE_HOME/auth.json"
  "$SWITCH" save personal
  run "$RUN" --list
  [ "$status" -eq 0 ]
  [[ "$output" == *"personal"* ]]
  [[ "$output" == *"ready"* ]]
}

@test "--init refuses an account that already has a credential" {
  fixture_chatgpt "$CODEX_LIVE_HOME/auth.json"
  "$SWITCH" save personal
  run "$RUN" --init personal
  [ "$status" -eq 1 ]
  [[ "$output" == *"already has a credential"* ]]
}

@test "--init creates the home and signs in" {
  cat > "$BATS_TEST_TMPDIR/stub-bin/codex" <<'EOF'
#!/usr/bin/env bash
if [ "$1" = "login" ]; then
  printf '{"auth_mode":"apikey","OPENAI_API_KEY":"sk-fake-from-login"}\n' > "$CODEX_HOME/auth.json"
fi
EOF
  chmod +x "$BATS_TEST_TMPDIR/stub-bin/codex"

  run "$RUN" --init fresh
  [ "$status" -eq 0 ]
  [ -f "$CODEX_ACCOUNTS_DIR/fresh/auth.json" ]
  perms=$(ls -l "$CODEX_ACCOUNTS_DIR/fresh/auth.json" | cut -c1-10)
  [ "$perms" = "-rw-------" ]
}

@test "the shared config.toml is symlinked into the account home" {
  printf 'model = "gpt-5"\n' > "$CODEX_LIVE_HOME/config.toml"
  fixture_chatgpt "$CODEX_LIVE_HOME/auth.json"
  "$SWITCH" save personal

  [ -L "$CODEX_ACCOUNTS_DIR/personal/config.toml" ]
  grep -q 'gpt-5' "$CODEX_ACCOUNTS_DIR/personal/config.toml"
}

@test "a real per-account config.toml is not replaced by the shared link" {
  printf 'model = "shared"\n' > "$CODEX_LIVE_HOME/config.toml"
  fixture_chatgpt "$CODEX_LIVE_HOME/auth.json"
  "$SWITCH" save personal

  rm "$CODEX_ACCOUNTS_DIR/personal/config.toml"
  printf 'model = "override"\n' > "$CODEX_ACCOUNTS_DIR/personal/config.toml"

  "$RUN" personal >/dev/null
  [ ! -L "$CODEX_ACCOUNTS_DIR/personal/config.toml" ]
  grep -q 'override' "$CODEX_ACCOUNTS_DIR/personal/config.toml"
}
