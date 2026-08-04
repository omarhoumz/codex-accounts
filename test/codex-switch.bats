#!/usr/bin/env bats
#
# codex-switch behaviour.

load helper

setup() {
  setup_env
  stub_codex 0
}

# --- help and arguments ---------------------------------------------------

@test "help is printed for -h" {
  run "$SWITCH" -h
  [ "$status" -eq 0 ]
  [[ "$output" == *"switch the active Codex account"* ]]
}

@test "no arguments prints usage and fails" {
  run "$SWITCH"
  [ "$status" -eq 1 ]
  [[ "$output" == *"USAGE"* ]]
}

@test "unknown command fails" {
  run "$SWITCH" frobnicate
  [ "$status" -eq 1 ]
  [[ "$output" == *"unknown command"* ]]
}

# --- name validation ------------------------------------------------------

@test "path traversal in an account name is rejected" {
  fixture_chatgpt "$CODEX_LIVE_HOME/auth.json"
  run "$SWITCH" save "../../evil"
  [ "$status" -eq 1 ]
  [[ "$output" == *"invalid account name"* ]]
}

@test "a name with a slash is rejected" {
  run "$SWITCH" use "foo/bar"
  [ "$status" -eq 1 ]
  [[ "$output" == *"invalid account name"* ]]
}

@test "an option-looking argument is not silently taken as a name" {
  run "$SWITCH" check "-rf"
  [ "$status" -eq 1 ]
  [[ "$output" == *"unknown option"* ]]
}

@test "a dash-leading name is rejected even after --" {
  run "$SWITCH" check -- "-rf"
  [ "$status" -eq 1 ]
  [[ "$output" == *"cannot start with"* ]]
}

# --- save -----------------------------------------------------------------

@test "save fails when not signed in" {
  run "$SWITCH" save personal
  [ "$status" -eq 1 ]
  [[ "$output" == *"not signed in"* ]]
}

@test "save stores the credential and activates it" {
  fixture_chatgpt "$CODEX_LIVE_HOME/auth.json"
  run "$SWITCH" save personal
  [ "$status" -eq 0 ]
  [ -f "$CODEX_ACCOUNTS_DIR/personal/auth.json" ]
  [ -L "$CODEX_LIVE_HOME/auth.json" ]
}

@test "save backs up the original auth.json" {
  fixture_chatgpt "$CODEX_LIVE_HOME/auth.json"
  run "$SWITCH" save personal
  [ "$status" -eq 0 ]
  [ -f "$CODEX_LIVE_HOME/auth.json.bak" ]
  grep -q "fake-access-token-for-tests" "$CODEX_LIVE_HOME/auth.json.bak"
}

@test "saved credentials are not world-readable" {
  fixture_chatgpt "$CODEX_LIVE_HOME/auth.json"
  chmod 644 "$CODEX_LIVE_HOME/auth.json"
  "$SWITCH" save personal
  perms=$(ls -l "$CODEX_ACCOUNTS_DIR/personal/auth.json" | cut -c1-10)
  [ "$perms" = "-rw-------" ]
}

@test "save refuses to overwrite without --force" {
  fixture_chatgpt "$CODEX_LIVE_HOME/auth.json"
  "$SWITCH" save personal
  run "$SWITCH" save personal
  [ "$status" -eq 1 ]
  [[ "$output" == *"already exists"* ]]
}

@test "save refuses to copy the active account under a new name" {
  fixture_chatgpt "$CODEX_LIVE_HOME/auth.json"
  "$SWITCH" save personal
  # auth.json now links to 'personal'; saving as 'work' would duplicate it.
  run "$SWITCH" save work
  [ "$status" -eq 1 ]
  [[ "$output" == *"belongs to account 'personal'"* ]]
}

@test "save refuses a corrupt credential but accepts it with --force" {
  fixture_corrupt "$CODEX_LIVE_HOME/auth.json"
  run "$SWITCH" save broken
  [ "$status" -eq 1 ]
  [[ "$output" == *"unhealthy"* ]]

  run "$SWITCH" save broken --force
  [ "$status" -eq 0 ]
}

@test "an API-key account saves cleanly" {
  # Regression guard: this shape has no access_token field at all.
  fixture_apikey "$CODEX_LIVE_HOME/auth.json"
  run "$SWITCH" save apiacct
  [ "$status" -eq 0 ]
  [[ "$output" == *"apikey"* ]]
}

# --- use ------------------------------------------------------------------

@test "use fails for an unknown account" {
  run "$SWITCH" use nope
  [ "$status" -eq 1 ]
  [[ "$output" == *"no such account"* ]]
}

@test "use switches between two accounts" {
  fixture_chatgpt "$CODEX_LIVE_HOME/auth.json"
  "$SWITCH" save personal

  rm "$CODEX_LIVE_HOME/auth.json"
  fixture_apikey "$CODEX_LIVE_HOME/auth.json"
  "$SWITCH" save work

  "$SWITCH" use personal
  [ "$("$SWITCH" which)" = "personal" ]

  "$SWITCH" use work
  [ "$("$SWITCH" which)" = "work" ]
}

@test "the active symlink resolves to the account file" {
  fixture_chatgpt "$CODEX_LIVE_HOME/auth.json"
  "$SWITCH" save personal
  target=$(readlink "$CODEX_LIVE_HOME/auth.json")
  [ "$target" = "$CODEX_ACCOUNTS_DIR/personal/auth.json" ]
}

# --- the property that motivates the symlink design -----------------------

@test "a token refreshed through the link updates the saved account" {
  fixture_chatgpt "$CODEX_LIVE_HOME/auth.json"
  "$SWITCH" save personal

  # Simulate Codex rotating the token: it writes to ~/.codex/auth.json, which is
  # a link. A copy-based swapper would strand the old token in the store.
  cat > "$CODEX_LIVE_HOME/auth.json" <<'JSON'
{"auth_mode":"chatgpt","tokens":{"access_token":"rotated-token"}}
JSON

  grep -q "rotated-token" "$CODEX_ACCOUNTS_DIR/personal/auth.json"
  [ -L "$CODEX_LIVE_HOME/auth.json" ]
}

# --- list / which ---------------------------------------------------------

@test "list reports when the store is empty" {
  run "$SWITCH" list
  [ "$status" -eq 0 ]
  [[ "$output" == *"no accounts saved yet"* ]]
}

@test "list shows mode, health and the active marker" {
  fixture_chatgpt "$CODEX_LIVE_HOME/auth.json"
  "$SWITCH" save personal
  run "$SWITCH" list
  [ "$status" -eq 0 ]
  [[ "$output" == *"personal"* ]]
  [[ "$output" == *"chatgpt"* ]]
  [[ "$output" == *"ok"* ]]
  [[ "$output" == *"* personal"* ]]
}

@test "which fails when no account is active" {
  run "$SWITCH" which
  [ "$status" -eq 1 ]
}

# --- check ----------------------------------------------------------------

@test "check passes for a healthy chatgpt account" {
  fixture_chatgpt "$CODEX_LIVE_HOME/auth.json"
  "$SWITCH" save personal
  run "$SWITCH" check personal
  [ "$status" -eq 0 ]
  [[ "$output" == *"credential present"* ]]
}

@test "check passes for an API-key account" {
  fixture_apikey "$CODEX_LIVE_HOME/auth.json"
  "$SWITCH" save apiacct
  run "$SWITCH" check apiacct
  [ "$status" -eq 0 ]
}

@test "check detects an empty auth.json" {
  fixture_chatgpt "$CODEX_LIVE_HOME/auth.json"
  "$SWITCH" save personal
  fixture_empty "$CODEX_ACCOUNTS_DIR/personal/auth.json"
  run "$SWITCH" check personal
  [ "$status" -eq 1 ]
  [[ "$output" == *"empty"* ]]
}

@test "check detects a credential-less auth.json" {
  fixture_chatgpt "$CODEX_LIVE_HOME/auth.json"
  "$SWITCH" save personal
  fixture_no_credential "$CODEX_ACCOUNTS_DIR/personal/auth.json"
  run "$SWITCH" check personal
  [ "$status" -eq 1 ]
  [[ "$output" == *"neither an access token nor an API key"* ]]
}

@test "check --deep reports what codex says" {
  fixture_chatgpt "$CODEX_LIVE_HOME/auth.json"
  "$SWITCH" save personal

  stub_codex 0
  run "$SWITCH" check personal --deep
  [ "$status" -eq 0 ]
  [[ "$output" == *"Codex accepts"* ]]

  stub_codex 1
  run "$SWITCH" check personal --deep
  [ "$status" -eq 1 ]
  [[ "$output" == *"Codex rejects"* ]]
}

# --- rm / restore ---------------------------------------------------------

@test "rm deletes a non-active account" {
  fixture_chatgpt "$CODEX_LIVE_HOME/auth.json"
  "$SWITCH" save personal
  rm "$CODEX_LIVE_HOME/auth.json"
  fixture_apikey "$CODEX_LIVE_HOME/auth.json"
  "$SWITCH" save work

  run "$SWITCH" rm personal --yes
  [ "$status" -eq 0 ]
  [ ! -d "$CODEX_ACCOUNTS_DIR/personal" ]
}

@test "rm refuses to delete the active account" {
  fixture_chatgpt "$CODEX_LIVE_HOME/auth.json"
  "$SWITCH" save personal
  run "$SWITCH" rm personal --yes
  [ "$status" -eq 1 ]
  [[ "$output" == *"active account"* ]]
}

@test "restore brings back the original credential" {
  fixture_chatgpt "$CODEX_LIVE_HOME/auth.json"
  "$SWITCH" save personal
  [ -L "$CODEX_LIVE_HOME/auth.json" ]

  run "$SWITCH" restore
  [ "$status" -eq 0 ]
  [ ! -L "$CODEX_LIVE_HOME/auth.json" ]
  [ -f "$CODEX_LIVE_HOME/auth.json" ]
  [ -d "$CODEX_ACCOUNTS_DIR/personal" ]
}

@test "restore fails when there is no backup" {
  run "$SWITCH" restore
  [ "$status" -eq 1 ]
  [[ "$output" == *"no backup"* ]]
}
