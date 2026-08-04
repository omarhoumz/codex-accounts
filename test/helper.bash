# shellcheck shell=bash
#
# Shared test setup. Every test runs against a scratch HOME so the suite can
# never read, write or delete a real credential.

setup_env() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd -P)"
  export REPO_ROOT

  TEST_HOME="$BATS_TEST_TMPDIR/home"
  mkdir -p "$TEST_HOME"
  export HOME="$TEST_HOME"

  export CODEX_LIVE_HOME="$TEST_HOME/.codex"
  export CODEX_ACCOUNTS_DIR="$TEST_HOME/.codex-accounts"
  mkdir -p "$CODEX_LIVE_HOME"

  # Real codex must never be invoked by the suite; --deep tests use a stub.
  export PATH="$BATS_TEST_TMPDIR/stub-bin:$PATH"
  mkdir -p "$BATS_TEST_TMPDIR/stub-bin"

  # The switch interlock asks pgrep whether codex is running. Without a stub the
  # suite reads the REAL host, so every `use` test fails whenever the developer
  # happens to have a Codex session open - and would be flaky in CI too. Default
  # to "nothing running"; the interlock tests install their own pgrep.
  stub_pgrep_none

  export NO_COLOR=1

  SWITCH="$REPO_ROOT/bin/codex-switch"
  RUN="$REPO_ROOT/bin/codex-run"
  export SWITCH RUN
}

# A pgrep that reports no codex process, so the interlock stays out of the way.
# Other queries fall through to the real pgrep.
stub_pgrep_none() {
  cat > "$BATS_TEST_TMPDIR/stub-bin/pgrep" <<'EOF'
#!/usr/bin/env bash
if [ "$1" = "-x" ] && [ "$2" = "codex" ]; then exit 1; fi
exec /usr/bin/pgrep "$@"
EOF
  chmod +x "$BATS_TEST_TMPDIR/stub-bin/pgrep"
}

# A pgrep that reports codex running with the given pids.
stub_pgrep_codex() {
  {
    printf '#!/usr/bin/env bash\n'
    printf 'if [ "$1" = "-x" ] && [ "$2" = "codex" ]; then\n'
    for pid in "$@"; do printf '  echo %s\n' "$pid"; done
    printf '  exit 0\nfi\nexit 1\n'
  } > "$BATS_TEST_TMPDIR/stub-bin/pgrep"
  chmod +x "$BATS_TEST_TMPDIR/stub-bin/pgrep"
}

# An OAuth/ChatGPT-style auth.json: the credential lives at .tokens.access_token.
fixture_chatgpt() {
  cat > "$1" <<'JSON'
{
  "auth_mode": "chatgpt",
  "tokens": {
    "access_token": "fake-access-token-for-tests",
    "refresh_token": "fake-refresh-token-for-tests",
    "account_id": "acct_fake"
  },
  "last_refresh": "2026-01-01T00:00:00Z"
}
JSON
}

# An API-key auth.json. Note there is no access_token field anywhere - this is
# the shape that a naive grep for "access_token" would wrongly call corrupt.
fixture_apikey() {
  cat > "$1" <<'JSON'
{
  "auth_mode": "apikey",
  "OPENAI_API_KEY": "sk-fake-key-for-tests-only"
}
JSON
}

# A chatgpt auth.json with a chosen identity and age, for the tests that turn on
# which account a credential belongs to and which copy of it is newest.
#   fixture_chatgpt_id FILE ACCOUNT_ID [LAST_REFRESH] [REFRESH_TOKEN]
fixture_chatgpt_id() {
  cat > "$1" <<JSON
{
  "auth_mode": "chatgpt",
  "tokens": {
    "id_token": "fake-id-token",
    "access_token": "fake-access-token",
    "refresh_token": "${4:-rt.fake.default}",
    "account_id": "$2"
  },
  "last_refresh": "${3:-2026-01-01T00:00:00Z}"
}
JSON
}

fixture_corrupt()      { printf '{ this is not json' > "$1"; }
fixture_empty()        { : > "$1"; }
fixture_no_credential() { printf '{"auth_mode":"chatgpt","tokens":{}}\n' > "$1"; }

# Install a fake `codex` whose `login status` exit code we control.
stub_codex() {
  cat > "$BATS_TEST_TMPDIR/stub-bin/codex" <<EOF
#!/usr/bin/env bash
if [ "\$1" = "login" ] && [ "\$2" = "status" ]; then exit ${1:-0}; fi
echo "stub-codex \$*"
exit 0
EOF
  chmod +x "$BATS_TEST_TMPDIR/stub-bin/codex"
}

remove_codex_stub() { rm -f "$BATS_TEST_TMPDIR/stub-bin/codex"; }
