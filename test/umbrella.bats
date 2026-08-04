#!/usr/bin/env bats
#
# codex-accounts is a dispatcher, so what matters is that it forwards faithfully
# and adds no second implementation of any verb.

load helper

setup() {
  setup_env
  stub_codex 0
  ACC="$REPO_ROOT/bin/codex-accounts"
  export ACC
}

@test "help lists every verb the tools implement" {
  run "$ACC" --help
  [ "$status" -eq 0 ]
  for verb in login relogin save use run which list check repair rm restore shell-init; do
    [[ "$output" == *"$verb"* ]] || { echo "help omits: $verb"; false; }
  done
}

@test "no arguments prints usage and fails" {
  run "$ACC"
  [ "$status" -eq 1 ]
  [[ "$output" == *"USAGE"* ]]
}

@test "--version matches codex-switch" {
  a=$("$ACC" --version | awk '{print $2}')
  b=$("$SWITCH" --version | awk '{print $2}')
  [ "$a" = "$b" ]
}

@test "an option before a command is rejected clearly" {
  run "$ACC" --force
  [ "$status" -eq 1 ]
  [[ "$output" == *"takes a command first"* ]]
}

# --- forwarding ------------------------------------------------------------

@test "list forwards to codex-switch" {
  fixture_chatgpt "$CODEX_LIVE_HOME/auth.json"
  "$SWITCH" save personal >/dev/null
  run "$ACC" list
  [ "$status" -eq 0 ]
  [[ "$output" == *"personal"* ]]
}

@test "use forwards, including its flags" {
  fixture_chatgpt "$CODEX_LIVE_HOME/auth.json"
  "$SWITCH" save personal >/dev/null
  rm -f "$CODEX_LIVE_HOME/auth.json"
  fixture_apikey "$CODEX_LIVE_HOME/auth.json"
  "$SWITCH" save work >/dev/null

  run "$ACC" use personal
  [ "$status" -eq 0 ]
  [ "$("$ACC" which)" = "personal" ]
}

@test "run forwards to codex-run with its arguments" {
  fixture_chatgpt "$CODEX_LIVE_HOME/auth.json"
  "$SWITCH" save personal >/dev/null
  run "$ACC" run personal exec "fix the build"
  [ "$status" -eq 0 ]
  [[ "$output" == *"exec fix the build"* ]]
}

@test "run with no account name fails" {
  run "$ACC" run
  [ "$status" -eq 1 ]
  [[ "$output" == *"run <account>"* ]]
}

@test "an unknown verb produces codex-switch's error, not a second one" {
  run "$ACC" frobnicate
  [ "$status" -eq 1 ]
  [[ "$output" == *"unknown command"* ]]
  # One list of valid commands, from one place.
  [ "$(printf '%s\n' "$output" | grep -c "unknown command")" -eq 1 ]
}

@test "shell-init forwards" {
  rc="$BATS_TEST_TMPDIR/rc"
  run "$ACC" shell-init --rc "$rc"
  [ "$status" -eq 0 ]
  grep -q "shell/codex-accounts.sh" "$rc"
}

@test "exit status is forwarded, not swallowed" {
  run "$ACC" which          # nothing active
  [ "$status" -eq 1 ]
}

@test "it works through an install symlink" {
  prefix="$BATS_TEST_TMPDIR/bin"
  "$REPO_ROOT/install.sh" --prefix "$prefix" >/dev/null
  [ -L "$prefix/codex-accounts" ]
  run "$prefix/codex-accounts" --version
  [ "$status" -eq 0 ]
  [[ "$output" == *"codex-accounts"* ]]
}

@test "the short commands remain available" {
  # The umbrella must not replace them; both spellings are supported.
  run "$SWITCH" --version
  [ "$status" -eq 0 ]
  run "$RUN" --version
  [ "$status" -eq 0 ]
}

# --- completions -----------------------------------------------------------

@test "list --names prints bare names, one per line" {
  fixture_chatgpt "$CODEX_LIVE_HOME/auth.json"
  "$SWITCH" save personal >/dev/null
  rm -f "$CODEX_LIVE_HOME/auth.json"
  fixture_apikey "$CODEX_LIVE_HOME/auth.json"
  "$SWITCH" save work >/dev/null

  run "$SWITCH" list --names
  [ "$status" -eq 0 ]
  [ "$output" = "personal
work" ]
}

@test "list --names is empty and succeeds with no accounts" {
  run "$SWITCH" list --names
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "the bash completion file is valid bash" {
  run bash -n "$REPO_ROOT/completions/codex-accounts.bash"
  [ "$status" -eq 0 ]
}

@test "the bash completion registers all three commands" {
  run bash -c "source '$REPO_ROOT/completions/codex-accounts.bash'; complete -p codex-accounts codex-switch codex-run"
  [ "$status" -eq 0 ]
  [[ "$output" == *"codex-accounts"* ]]
  [[ "$output" == *"codex-switch"* ]]
  [[ "$output" == *"codex-run"* ]]
}

@test "the bash completion offers account names for use" {
  fixture_chatgpt "$CODEX_LIVE_HOME/auth.json"
  "$SWITCH" save personal >/dev/null

  # Drive the completion function the way bash would. PATH is PREPENDED, not
  # replaced: codex-switch needs basename and friends, and losing /usr/bin makes
  # the account list silently empty.
  run env PATH="$(dirname "$SWITCH"):$PATH" bash -c "
    source '$REPO_ROOT/completions/codex-accounts.bash'
    COMP_WORDS=(codex-switch use '')
    COMP_CWORD=2
    _codex_accounts_complete
    printf '%s\n' \"\${COMPREPLY[@]}\"
  "
  [ "$status" -eq 0 ]
  [[ "$output" == *"personal"* ]]
}

@test "the zsh completion file parses as zsh" {
  if ! command -v zsh >/dev/null 2>&1; then skip "zsh not installed"; fi
  run zsh -n "$REPO_ROOT/completions/_codex-accounts"
  [ "$status" -eq 0 ]
}

@test "the zsh completion declares all three commands" {
  head -1 "$REPO_ROOT/completions/_codex-accounts" | grep -q "compdef codex-accounts codex-switch codex-run"
}

@test "the shell snippet still parses as both shells" {
  run bash -n "$REPO_ROOT/shell/codex-accounts.sh"
  [ "$status" -eq 0 ]
  if command -v zsh >/dev/null 2>&1; then
    run zsh -n "$REPO_ROOT/shell/codex-accounts.sh"
    [ "$status" -eq 0 ]
  fi
}

@test "the bash completion works on bash 3.2 (no mapfile)" {
  # macOS still ships bash 3.2, which has no mapfile. If the completion relies on
  # it, every candidate list comes back empty and the failure is silent.
  ! grep -q "mapfile" "$REPO_ROOT/completions/codex-accounts.bash"
  run bash -c "source '$REPO_ROOT/completions/codex-accounts.bash'; type _ca_reply >/dev/null"
  [ "$status" -eq 0 ]
}

@test "the bash completion offers verbs at the first word" {
  run bash -c "
    source '$REPO_ROOT/completions/codex-accounts.bash'
    COMP_WORDS=(codex-switch '')
    COMP_CWORD=1
    _codex_accounts_complete
    printf '%s\n' \"\${COMPREPLY[@]}\"
  "
  [ "$status" -eq 0 ]
  [[ "$output" == *"login"* ]]
  [[ "$output" == *"repair"* ]]
  # `run` belongs to the umbrella only.
  [[ "$output" != *"run"* ]]
}

@test "the bash completion offers run only on the umbrella" {
  run bash -c "
    source '$REPO_ROOT/completions/codex-accounts.bash'
    COMP_WORDS=(codex-accounts '')
    COMP_CWORD=1
    _codex_accounts_complete
    printf '%s\n' \"\${COMPREPLY[@]}\"
  "
  [[ "$output" == *"run"* ]]
}

@test "the bash completion offers flags after an account name" {
  run bash -c "
    source '$REPO_ROOT/completions/codex-accounts.bash'
    COMP_WORDS=(codex-switch check personal '')
    COMP_CWORD=3
    _codex_accounts_complete
    printf '%s\n' \"\${COMPREPLY[@]}\"
  "
  [[ "$output" == *"--deep"* ]]
}

@test "the zsh completion offers live account names" {
  if ! command -v zsh >/dev/null 2>&1; then skip "zsh not installed"; fi
  fixture_chatgpt "$CODEX_LIVE_HOME/auth.json"
  "$SWITCH" save personal >/dev/null

  # Stub just enough of the completion system to call the helper. _describe takes
  # the array NAME as its last argument.
  run env PATH="$(dirname "$SWITCH"):$PATH" zsh -f -c "
    _describe() { local n=\${@[-1]}; print -r -- \"OFFERED: \${(P)n}\" }
    source '$REPO_ROOT/completions/_codex-accounts' 2>/dev/null
    _codex_accounts_names
  "
  [ "$status" -eq 0 ]
  [[ "$output" == *"personal"* ]]
}

@test "the zsh completion offers run only for the umbrella" {
  if ! command -v zsh >/dev/null 2>&1; then skip "zsh not installed"; fi
  run zsh -f -c "
    _describe() { local n=\${@[-1]}; print -r -- \"\${(P)n}\" }
    source '$REPO_ROOT/completions/_codex-accounts' 2>/dev/null
    service=codex-switch; _codex_accounts_verbs
    print '---'
    service=codex-accounts; _codex_accounts_verbs
  "
  [ "$status" -eq 0 ]
  before=${output%%---*}
  after=${output#*---}
  [[ "$before" != *"run:"* ]]
  [[ "$after" == *"run:"* ]]
}

# --- --version is discoverable, not just present -------------------------

@test "every command documents --version in its help" {
  for c in codex-accounts codex-switch codex-run; do
    run "$REPO_ROOT/bin/$c" --help
    [ "$status" -eq 0 ]
    [[ "$output" == *"--version"* ]] || { echo "$c help omits --version"; false; }
  done
}

@test "every command answers --version and -V" {
  for c in codex-accounts codex-switch codex-run; do
    run "$REPO_ROOT/bin/$c" --version
    [ "$status" -eq 0 ]
    [[ "$output" == *"$c"* ]]
    run "$REPO_ROOT/bin/$c" -V
    [ "$status" -eq 0 ]
    [[ "$output" == *"$c"* ]]
  done
}

@test "all three report the same version" {
  a=$("$REPO_ROOT/bin/codex-accounts" --version | awk '{print $2}')
  b=$("$REPO_ROOT/bin/codex-switch" --version | awk '{print $2}')
  c=$("$REPO_ROOT/bin/codex-run" --version | awk '{print $2}')
  [ "$a" = "$b" ] && [ "$b" = "$c" ]
}

@test "the bash completion offers --version at the first word" {
  run bash -c "
    source '$REPO_ROOT/completions/codex-accounts.bash'
    COMP_WORDS=(codex-accounts --)
    COMP_CWORD=1
    _codex_accounts_complete
    printf '%s\n' \"\${COMPREPLY[@]}\"
  "
  [[ "$output" == *"--version"* ]]
}

# --- --version also reports the Codex being driven ------------------------
#
# What these tools do depends on how Codex stores and rotates credentials, so a
# bug report needs both numbers without anyone having to ask.

@test "--version reports the codex version too" {
  cat > "$BATS_TEST_TMPDIR/stub-bin/codex" <<'EOF'
#!/usr/bin/env bash
[ "$1" = "--version" ] && { echo "codex-cli 9.9.9"; exit 0; }
exit 0
EOF
  chmod +x "$BATS_TEST_TMPDIR/stub-bin/codex"

  for c in codex-accounts codex-switch codex-run; do
    run "$REPO_ROOT/bin/$c" --version
    [ "$status" -eq 0 ]
    [[ "$output" == *"$c"* ]]
    [[ "$output" == *"codex 9.9.9"* ]] || { echo "$c did not report codex: $output"; false; }
    # The prefix codex prints must not leak through.
    [[ "$output" != *"codex-cli"* ]]
  done
}

@test "our version stays on the first line, for scripts" {
  cat > "$BATS_TEST_TMPDIR/stub-bin/codex" <<'EOF'
#!/usr/bin/env bash
[ "$1" = "--version" ] && { echo "codex-cli 9.9.9"; exit 0; }
EOF
  chmod +x "$BATS_TEST_TMPDIR/stub-bin/codex"

  run "$REPO_ROOT/bin/codex-switch" --version
  first=$(printf '%s\n' "$output" | head -1)
  [ "$(printf '%s' "$first" | awk '{print $1}')" = "codex-switch" ]
  [ -n "$(printf '%s' "$first" | awk '{print $2}')" ]
}

@test "--version says so plainly when codex is absent" {
  remove_codex_stub
  run env PATH="/usr/bin:/bin" "$REPO_ROOT/bin/codex-switch" --version
  [ "$status" -eq 0 ]
  [[ "$output" == *"codex-switch"* ]]
  [[ "$output" == *"codex not installed"* ]]
}

@test "--version survives a codex that prints nothing" {
  cat > "$BATS_TEST_TMPDIR/stub-bin/codex" <<'EOF'
#!/usr/bin/env bash
exit 1
EOF
  chmod +x "$BATS_TEST_TMPDIR/stub-bin/codex"

  run "$REPO_ROOT/bin/codex-switch" --version
  [ "$status" -eq 0 ]
  [[ "$output" == *"version unknown"* ]]
}
