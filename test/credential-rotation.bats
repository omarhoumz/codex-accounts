#!/usr/bin/env bats
#
# Regression tests for the credential-rotation bug.
#
# Observed 2026-08-04 with two real accounts: `codex-run work` failed with
# HTTP 401 token_invalidated. Cause was not file corruption but server-side
# rotation - OpenAI invalidates an account's previous refresh token when a new
# login issues one, so any stored copy older than the newest login is dead.
#
# Two defects combined to produce it:
#
#   1. `codex-switch use` replaced a regular-file auth.json (what any fresh
#      `codex login` leaves behind) with a symlink to the stored copy, throwing
#      the newer credential away.
#   2. The documented setup flow ran `codex logout && codex login` in the shared
#      home, which is precisely how a newer credential ends up sitting there.
#
# ACCT_A and ACCT_B stand in for the two real account_ids.

load helper

ACCT_A="7d49d1ed-aaaa-4e4e-aa0d-a0725c43b6c8"
ACCT_B="37c74df1-bbbb-4686-b73e-5373a131239a"

setup() {
  setup_env
  stub_codex 0
}

# Build a two-account store, leaving 'work' active, as a normal setup would.
two_accounts() {
  fixture_chatgpt_id "$CODEX_LIVE_HOME/auth.json" "$ACCT_A" "2026-01-01T00:00:00Z" "rt.personal.old"
  "$SWITCH" save personal >/dev/null
  rm -f "$CODEX_LIVE_HOME/auth.json"
  fixture_chatgpt_id "$CODEX_LIVE_HOME/auth.json" "$ACCT_B" "2026-01-01T00:00:00Z" "rt.work.v1"
  "$SWITCH" save work >/dev/null
}

# --- defect 1: a newer live credential must not be discarded ---------------

@test "use adopts a newer live credential into its owning account" {
  two_accounts

  # A fresh `codex login` as personal: regular file in the shared home, newer
  # than the stored copy, and the stored copy is now dead server-side.
  rm -f "$CODEX_LIVE_HOME/auth.json"
  fixture_chatgpt_id "$CODEX_LIVE_HOME/auth.json" "$ACCT_A" "2026-06-01T00:00:00Z" "rt.personal.NEW"

  run "$SWITCH" use work
  [ "$status" -eq 0 ]

  # The new token must have been filed under personal, not thrown away.
  grep -q "rt.personal.NEW" "$CODEX_ACCOUNTS_DIR/personal/auth.json"
  [ "$("$SWITCH" which)" = "work" ]
}

@test "adopting is reported, not silent" {
  two_accounts
  rm -f "$CODEX_LIVE_HOME/auth.json"
  fixture_chatgpt_id "$CODEX_LIVE_HOME/auth.json" "$ACCT_A" "2026-06-01T00:00:00Z" "rt.personal.NEW"

  run "$SWITCH" use work
  [[ "$output" == *"personal"* ]]
  [[ "$output" == *"adopted"* ]]
}

@test "an older live credential does not overwrite a newer stored one" {
  two_accounts

  # personal gets a newer stored copy...
  fixture_chatgpt_id "$CODEX_ACCOUNTS_DIR/personal/auth.json" \
    "$ACCT_A" "2026-06-01T00:00:00Z" "rt.personal.NEWEST"

  # ...while a stale copy of the same account sits in the shared home.
  rm -f "$CODEX_LIVE_HOME/auth.json"
  fixture_chatgpt_id "$CODEX_LIVE_HOME/auth.json" "$ACCT_A" "2026-02-01T00:00:00Z" "rt.personal.STALE"

  run "$SWITCH" use work
  [ "$status" -eq 0 ]
  grep -q "rt.personal.NEWEST" "$CODEX_ACCOUNTS_DIR/personal/auth.json"
  ! grep -q "rt.personal.STALE" "$CODEX_ACCOUNTS_DIR/personal/auth.json"
}

@test "a live credential belonging to no known account is preserved and flagged" {
  two_accounts
  rm -f "$CODEX_LIVE_HOME/auth.json"
  fixture_chatgpt_id "$CODEX_LIVE_HOME/auth.json" "cccccccc-dddd-0000-1111-222222222222" \
    "2026-06-01T00:00:00Z" "rt.stranger"

  run "$SWITCH" use work
  [ "$status" -eq 0 ]
  [[ "$output" == *"does not belong to any saved account"* ]]

  # Recoverable: the timestamped backup still holds it.
  found=0
  for b in "$CODEX_LIVE_HOME"/auth.json.*.bak; do
    grep -q "rt.stranger" "$b" 2>/dev/null && found=1
  done
  [ "$found" -eq 1 ]
}

# --- defect 2: detecting a stored credential that has been superseded ------

@test "use refuses a credential a later login has invalidated" {
  two_accounts

  # Exactly the observed situation: a later login for 'work' happened, its token
  # was snapshotted into a backup, and the stored copy is now dead server-side.
  fixture_chatgpt_id "$CODEX_LIVE_HOME/auth.json.20260601-120000.bak" \
    "$ACCT_B" "2026-06-01T00:00:00Z" "rt.work.v2"

  run "$SWITCH" use work
  [ "$status" -eq 1 ]
  [[ "$output" == *"invalidated by a later login"* ]]
  [[ "$output" == *"relogin work"* ]]
}

@test "--force overrides the invalidated-credential refusal" {
  two_accounts
  fixture_chatgpt_id "$CODEX_LIVE_HOME/auth.json.20260601-120000.bak" \
    "$ACCT_B" "2026-06-01T00:00:00Z" "rt.work.v2"

  run "$SWITCH" use work --force
  [ "$status" -eq 0 ]
}

@test "use proceeds when the stored credential is the newest" {
  two_accounts
  fixture_chatgpt_id "$CODEX_LIVE_HOME/auth.json.20250101-120000.bak" \
    "$ACCT_B" "2025-01-01T00:00:00Z" "rt.work.ancient"

  run "$SWITCH" use work
  [ "$status" -eq 0 ]
  [[ "$output" != *"invalidated"* ]]
}

# --- the bare `codex login` hole: contamination through the symlink --------

@test "identity is recorded when an account is saved" {
  two_accounts
  [ -f "$CODEX_ACCOUNTS_DIR/personal/account.json" ]
  grep -q "$ACCT_A" "$CODEX_ACCOUNTS_DIR/personal/account.json"
}

@test "codex-run refuses an account whose credential was swapped" {
  two_accounts

  # Simulate a bare `codex login` as personal while 'work' was active: it writes
  # THROUGH the symlink, so work/auth.json now holds personal's credential.
  fixture_chatgpt_id "$CODEX_ACCOUNTS_DIR/work/auth.json" \
    "$ACCT_A" "2026-06-01T00:00:00Z" "rt.personal.viaSymlink"

  run "$RUN" work
  [ "$status" -eq 1 ]
  [[ "$output" == *"different account than when it was saved"* ]]
  [[ "$output" == *"belongs to 'personal'"* ]]
  [[ "$output" == *"codex-switch repair"* ]]
  # Codex must not have been launched with the wrong identity.
  [[ "$output" != *"stub-codex"* ]]
}

@test "use refuses an account whose credential was swapped" {
  two_accounts
  fixture_chatgpt_id "$CODEX_ACCOUNTS_DIR/work/auth.json" \
    "$ACCT_A" "2026-06-01T00:00:00Z" "rt.personal.viaSymlink"

  run "$SWITCH" use work
  [ "$status" -eq 1 ]
  [[ "$output" == *"different account than when it was saved"* ]]
}

@test "repair re-files a swapped credential to its rightful account" {
  two_accounts
  fixture_chatgpt_id "$CODEX_ACCOUNTS_DIR/work/auth.json" \
    "$ACCT_A" "2026-06-01T00:00:00Z" "rt.personal.viaSymlink"

  run "$SWITCH" repair --yes
  [ "$status" -eq 0 ]
  [[ "$output" == *"moved"* ]]

  # personal gets the newer credential...
  grep -q "rt.personal.viaSymlink" "$CODEX_ACCOUNTS_DIR/personal/auth.json"
  # ...and work is left needing a fresh sign-in rather than a wrong one.
  [ ! -f "$CODEX_ACCOUNTS_DIR/work/auth.json" ]
  [[ "$output" == *"relogin work"* ]]
}

@test "repair is a no-op on a healthy store" {
  two_accounts
  run "$SWITCH" repair --yes
  [ "$status" -eq 0 ]
  [[ "$output" == *"all accounts hold the identity they were saved with"* ]]
  [ -f "$CODEX_ACCOUNTS_DIR/work/auth.json" ]
}

@test "accounts saved before metadata existed adopt their current identity" {
  two_accounts
  # An older store has no account.json at all.
  rm -f "$CODEX_ACCOUNTS_DIR"/*/account.json

  run "$SWITCH" use work
  [ "$status" -eq 0 ]
  [ -f "$CODEX_ACCOUNTS_DIR/work/account.json" ]
  grep -q "$ACCT_B" "$CODEX_ACCOUNTS_DIR/work/account.json"
}

@test "relogin refreshes in place and keeps the account active" {
  two_accounts
  cat > "$BATS_TEST_TMPDIR/stub-bin/codex" <<EOF
#!/usr/bin/env bash
if [ "\$1" = "login" ]; then
  printf '{"auth_mode":"chatgpt","tokens":{"access_token":"a","refresh_token":"rt.work.RENEWED","account_id":"$ACCT_B"},"last_refresh":"2026-09-01T00:00:00Z"}\n' > "\$CODEX_HOME/auth.json"
fi
EOF
  chmod +x "$BATS_TEST_TMPDIR/stub-bin/codex"

  "$SWITCH" use work >/dev/null
  run "$SWITCH" relogin work
  [ "$status" -eq 0 ]
  grep -q "rt.work.RENEWED" "$CODEX_ACCOUNTS_DIR/work/auth.json"
  [ "$("$SWITCH" which)" = "work" ]
}

# --- the duplicate-account trap -------------------------------------------

@test "save refuses a credential whose account already has a directory" {
  two_accounts

  # Signing in without switching browser accounts re-authorizes the SAME
  # account into a second directory. Both copies then rotate against each
  # other and both die.
  rm -f "$CODEX_LIVE_HOME/auth.json"
  fixture_chatgpt_id "$CODEX_LIVE_HOME/auth.json" "$ACCT_A" "2026-06-01T00:00:00Z" "rt.dupe"

  run "$SWITCH" save personal2
  [ "$status" -eq 1 ]
  [[ "$output" == *"same account"* ]]
  [[ "$output" == *"personal"* ]]
  [ ! -d "$CODEX_ACCOUNTS_DIR/personal2" ]
}

@test "re-saving the same account under its own name is allowed" {
  two_accounts
  rm -f "$CODEX_LIVE_HOME/auth.json"
  fixture_chatgpt_id "$CODEX_LIVE_HOME/auth.json" "$ACCT_A" "2026-06-01T00:00:00Z" "rt.personal.NEW"

  run "$SWITCH" save personal --force
  [ "$status" -eq 0 ]
  grep -q "rt.personal.NEW" "$CODEX_ACCOUNTS_DIR/personal/auth.json"
}

@test "an API-key credential is exempt from the duplicate check" {
  # API-key auth.json carries no account_id, so identity cannot be compared.
  fixture_apikey "$CODEX_LIVE_HOME/auth.json"
  "$SWITCH" save api1 >/dev/null
  rm -f "$CODEX_LIVE_HOME/auth.json"
  fixture_apikey "$CODEX_LIVE_HOME/auth.json"

  run "$SWITCH" save api2
  [ "$status" -eq 0 ]
}

# --- logging in without going through the shared home ---------------------

@test "login signs in to the account's own home" {
  cat > "$BATS_TEST_TMPDIR/stub-bin/codex" <<'EOF'
#!/usr/bin/env bash
if [ "$1" = "login" ]; then
  echo "CODEX_HOME_WAS=$CODEX_HOME"
  printf '{"auth_mode":"chatgpt","tokens":{"access_token":"a","refresh_token":"rt.fresh","account_id":"acct-new"},"last_refresh":"2026-06-01T00:00:00Z"}\n' > "$CODEX_HOME/auth.json"
fi
EOF
  chmod +x "$BATS_TEST_TMPDIR/stub-bin/codex"

  run "$SWITCH" login newacct
  [ "$status" -eq 0 ]
  # The login must target the account directory, never the shared home.
  [[ "$output" == *"CODEX_HOME_WAS=$CODEX_ACCOUNTS_DIR/newacct"* ]]
  grep -q "rt.fresh" "$CODEX_ACCOUNTS_DIR/newacct/auth.json"
}

@test "login refuses to reuse a name that already exists" {
  two_accounts
  run "$SWITCH" login personal
  [ "$status" -eq 1 ]
  [[ "$output" == *"already exists"* ]]
}

# --- the running-Codex interlock message ----------------------------------
#
# The refusal used to say only "quit it first". In practice the process is not
# always an interactive session you can see - a lingering `codex mcp-server`, an
# orphaned child or the desktop app all match - so it has to name the pids.

@test "the running-codex refusal names the pids" {
  two_accounts

  # A fake pgrep that reports codex as running, with known pids.
  cat > "$BATS_TEST_TMPDIR/stub-bin/pgrep" <<'EOF2'
#!/usr/bin/env bash
if [ "$1" = "-x" ] && [ "$2" = "codex" ]; then printf '31337\n31338\n'; exit 0; fi
exit 1
EOF2
  chmod +x "$BATS_TEST_TMPDIR/stub-bin/pgrep"

  run "$SWITCH" use personal
  [ "$status" -eq 1 ]
  [[ "$output" == *"31337"* ]]
  [[ "$output" == *"31338"* ]]
  [[ "$output" == *"mcp-server"* ]]
  [ "$("$SWITCH" which)" = "work" ]
}

@test "--force still overrides the running-codex interlock" {
  two_accounts
  cat > "$BATS_TEST_TMPDIR/stub-bin/pgrep" <<'EOF2'
#!/usr/bin/env bash
if [ "$1" = "-x" ] && [ "$2" = "codex" ]; then printf '31337\n'; exit 0; fi
exit 1
EOF2
  chmod +x "$BATS_TEST_TMPDIR/stub-bin/pgrep"

  run "$SWITCH" use personal --force
  [ "$status" -eq 0 ]
  [ "$("$SWITCH" which)" = "personal" ]
}
