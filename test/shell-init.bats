#!/usr/bin/env bats
#
# install.sh --shell-init writes into the user's shell rc file, so it has to be
# exact: idempotent, marker-delimited, and removable without disturbing anything
# else in there.

load helper

setup() {
  setup_env
  PREFIX="$BATS_TEST_TMPDIR/bin"
  RC="$BATS_TEST_TMPDIR/rc/.zshrc"
  export PREFIX RC
  INSTALL="$REPO_ROOT/install.sh"
  export INSTALL

  mkdir -p "$(dirname "$RC")"
  printf '# my shell config\nexport EDITOR=vim\n' > "$RC"
}

@test "shell integration is not added unless asked for" {
  run "$INSTALL" --prefix "$PREFIX" --rc "$RC"
  [ "$status" -eq 0 ]
  ! grep -q "codex-accounts" "$RC"
  # ...but it is advertised, along with what you give up by skipping it.
  [[ "$output" == *"--shell-init"* ]]
  [[ "$output" == *"cannot stop the login itself"* ]]
}

@test "--shell-init appends a marked block" {
  run "$INSTALL" --prefix "$PREFIX" --rc "$RC" --shell-init
  [ "$status" -eq 0 ]
  grep -q ">>> codex-accounts >>>" "$RC"
  grep -q "shell/codex-accounts.sh" "$RC"
  grep -q "<<< codex-accounts <<<" "$RC"
}

@test "existing rc contents are preserved" {
  "$INSTALL" --prefix "$PREFIX" --rc "$RC" --shell-init
  grep -q "export EDITOR=vim" "$RC"
  grep -q "# my shell config" "$RC"
}

@test "--shell-init is idempotent" {
  "$INSTALL" --prefix "$PREFIX" --rc "$RC" --shell-init
  run "$INSTALL" --prefix "$PREFIX" --rc "$RC" --shell-init
  [ "$status" -eq 0 ]
  [[ "$output" == *"already present"* ]]
  [ "$(grep -c ">>> codex-accounts >>>" "$RC")" -eq 1 ]
}

@test "the sourced path actually exists" {
  "$INSTALL" --prefix "$PREFIX" --rc "$RC" --shell-init
  path=$(grep -o '"[^"]*shell/codex-accounts.sh"' "$RC" | tr -d '"')
  [ -f "$path" ]
}

@test "the appended block is valid shell" {
  "$INSTALL" --prefix "$PREFIX" --rc "$RC" --shell-init
  run bash -n "$RC"
  [ "$status" -eq 0 ]
}

@test "sourcing the rc file gives you the wrapper" {
  "$INSTALL" --prefix "$PREFIX" --rc "$RC" --shell-init
  mkdir -p "$CODEX_ACCOUNTS_DIR/personal"
  stub_codex 0
  run bash -c "set +e; . '$RC'; codex login"
  [[ "$output" == *"managed by codex-accounts"* ]]
}

@test "uninstall removes the block and leaves the rest intact" {
  "$INSTALL" --prefix "$PREFIX" --rc "$RC" --shell-init
  run "$INSTALL" --prefix "$PREFIX" --rc "$RC" --uninstall
  [ "$status" -eq 0 ]
  ! grep -q "codex-accounts" "$RC"
  grep -q "export EDITOR=vim" "$RC"
  grep -q "# my shell config" "$RC"
}

@test "uninstall is harmless when the block was never added" {
  before=$(cat "$RC")
  run "$INSTALL" --prefix "$PREFIX" --rc "$RC" --uninstall
  [ "$status" -eq 0 ]
  [ "$(cat "$RC")" = "$before" ]
}

@test "uninstall leaves an unrelated rc file untouched" {
  printf 'export PATH="/opt/bin:$PATH"\nalias ll="ls -la"\n' > "$RC"
  run "$INSTALL" --prefix "$PREFIX" --rc "$RC" --uninstall
  [ "$status" -eq 0 ]
  grep -q 'alias ll' "$RC"
  [ "$(wc -l < "$RC")" -eq 2 ]
}

@test "a missing rc file is created" {
  fresh="$BATS_TEST_TMPDIR/rc/.brand-new-rc"
  run "$INSTALL" --prefix "$PREFIX" --rc "$fresh" --shell-init
  [ "$status" -eq 0 ]
  grep -q "shell/codex-accounts.sh" "$fresh"
}

# --- the same thing via the tool, which is what brew users run ------------
#
# Homebrew may not edit dotfiles, so `brew install` can only print a caveat
# pointing at `codex-switch shell-init`. That path must work identically.

@test "codex-switch shell-init adds the block" {
  run "$REPO_ROOT/bin/codex-switch" shell-init --rc "$RC"
  [ "$status" -eq 0 ]
  grep -q ">>> codex-accounts >>>" "$RC"
  grep -q "shell/codex-accounts.sh" "$RC"
}

@test "codex-switch shell-init --remove takes it out" {
  "$REPO_ROOT/bin/codex-switch" shell-init --rc "$RC"
  run "$REPO_ROOT/bin/codex-switch" shell-init --rc "$RC" --remove
  [ "$status" -eq 0 ]
  ! grep -q "codex-accounts" "$RC"
  grep -q "export EDITOR=vim" "$RC"
}

@test "codex-switch shell-init is idempotent" {
  "$REPO_ROOT/bin/codex-switch" shell-init --rc "$RC"
  run "$REPO_ROOT/bin/codex-switch" shell-init --rc "$RC"
  [[ "$output" == *"already present"* ]]
  [ "$(grep -c ">>> codex-accounts >>>" "$RC")" -eq 1 ]
}

@test "codex-switch shell-init --print reports the snippet path" {
  run "$REPO_ROOT/bin/codex-switch" shell-init --print
  [ "$status" -eq 0 ]
  [ -f "$output" ]
  case "$output" in */shell/codex-accounts.sh) ;; *) false ;; esac
}

@test "shell-init --remove on a clean rc is harmless" {
  run "$REPO_ROOT/bin/codex-switch" shell-init --rc "$RC" --remove
  [ "$status" -eq 0 ]
  [[ "$output" == *"no shell integration"* ]]
}

@test "install.sh --shell-init and the tool produce the same block" {
  # One implementation, two entry points: install.sh delegates to the tool.
  "$INSTALL" --prefix "$PREFIX" --rc "$RC" --shell-init
  viaInstall=$(grep -c "" "$RC")
  "$INSTALL" --prefix "$PREFIX" --rc "$RC" --uninstall
  "$REPO_ROOT/bin/codex-switch" shell-init --rc "$RC"
  viaTool=$(grep -c "" "$RC")
  [ "$viaInstall" -eq "$viaTool" ]
}

@test "the snippet resolves through the installed symlink" {
  # Under brew, bin/codex-switch is a symlink into libexec/tools/. The snippet
  # must still be found beside it rather than relative to the symlink.
  "$INSTALL" --prefix "$PREFIX"
  run "$PREFIX/codex-switch" shell-init --print
  [ "$status" -eq 0 ]
  [ -f "$output" ]
}

# --- unwritable rc file ---------------------------------------------------
#
# Seen for real: oh-my-zsh installed with sudo left ~/.zshrc owned by root, so
# the append failed with a raw shell "Permission denied" and a vague error that
# named no cause and no way forward.

@test "an unwritable rc file fails with an actionable message" {
  chmod 444 "$RC"
  run "$REPO_ROOT/bin/codex-switch" shell-init --rc "$RC"
  [ "$status" -eq 1 ]
  [[ "$output" == *"not writable by you"* ]]
  [[ "$output" == *"sudo chown"* ]]
  [[ "$output" == *"--rc"* ]]
  [[ "$output" == *"shell/codex-accounts.sh"* ]]
  # No raw redirect failure leaking through.
  [[ "$output" != *"Permission denied"* ]]
}

@test "an unwritable rc file is left untouched" {
  before=$(cat "$RC")
  chmod 444 "$RC"
  run "$REPO_ROOT/bin/codex-switch" shell-init --rc "$RC"
  chmod 644 "$RC"
  [ "$(cat "$RC")" = "$before" ]
}

@test "--remove on an unwritable rc file explains rather than half-failing" {
  "$REPO_ROOT/bin/codex-switch" shell-init --rc "$RC"
  chmod 444 "$RC"
  run "$REPO_ROOT/bin/codex-switch" shell-init --rc "$RC" --remove
  chmod 644 "$RC"
  [ "$status" -eq 1 ]
  [[ "$output" == *"not writable by you"* ]]
  # The block must still be intact, not partially rewritten.
  grep -q ">>> codex-accounts >>>" "$RC"
}

@test "an unwritable parent directory is reported too" {
  d="$BATS_TEST_TMPDIR/locked"
  mkdir -p "$d"
  chmod 500 "$d"
  run "$REPO_ROOT/bin/codex-switch" shell-init --rc "$d/.zshrc"
  chmod 700 "$d"
  [ "$status" -eq 1 ]
  [[ "$output" == *"not writable"* ]]
  [[ "$output" == *"shell/codex-accounts.sh"* ]]
}

@test "the writable case still works after all that" {
  run "$REPO_ROOT/bin/codex-switch" shell-init --rc "$RC"
  [ "$status" -eq 0 ]
  grep -q "shell/codex-accounts.sh" "$RC"
}

# --- uninstall must not disarm another install ----------------------------
#
# Seen for real: uninstalling the from-source copy stripped the rc line even
# though a Homebrew copy still provided the wrapper, silently disarming the
# codex login guard.

@test "--only-mine leaves a line pointing at another install alone" {
  # An rc line from a different install, e.g. Homebrew's libexec.
  cat >> "$RC" <<EOF

# >>> codex-accounts >>>
source "/opt/homebrew/Cellar/codex-accounts/9.9.9/libexec/shell/codex-accounts.sh"
# <<< codex-accounts <<<
EOF

  run "$REPO_ROOT/bin/codex-switch" shell-init --rc "$RC" --remove --only-mine
  [ "$status" -eq 0 ]
  [[ "$output" == *"points at another install"* ]]
  grep -q "9.9.9" "$RC"
}

@test "--only-mine does remove a line pointing at this install" {
  "$REPO_ROOT/bin/codex-switch" shell-init --rc "$RC"
  run "$REPO_ROOT/bin/codex-switch" shell-init --rc "$RC" --remove --only-mine
  [ "$status" -eq 0 ]
  ! grep -q "codex-accounts" "$RC"
}

@test "--remove without --only-mine removes regardless of install" {
  cat >> "$RC" <<EOF

# >>> codex-accounts >>>
source "/somewhere/else/shell/codex-accounts.sh"
# <<< codex-accounts <<<
EOF
  run "$REPO_ROOT/bin/codex-switch" shell-init --rc "$RC" --remove
  [ "$status" -eq 0 ]
  ! grep -q "codex-accounts" "$RC"
}

@test "install.sh --uninstall keeps another install's integration" {
  cat >> "$RC" <<EOF

# >>> codex-accounts >>>
source "/opt/homebrew/Cellar/codex-accounts/9.9.9/libexec/shell/codex-accounts.sh"
# <<< codex-accounts <<<
EOF
  "$INSTALL" --prefix "$PREFIX" >/dev/null
  run "$INSTALL" --prefix "$PREFIX" --rc "$RC" --uninstall
  [ "$status" -eq 0 ]
  grep -q "9.9.9" "$RC"
  [ ! -e "$PREFIX/codex-switch" ]
}

@test "install.sh --uninstall still removes its own integration" {
  "$INSTALL" --prefix "$PREFIX" --rc "$RC" --shell-init >/dev/null
  run "$INSTALL" --prefix "$PREFIX" --rc "$RC" --uninstall
  [ "$status" -eq 0 ]
  ! grep -q "codex-accounts" "$RC"
}

# --- Homebrew's versioned path must not reach a shell rc file -------------

@test "a Cellar path is rewritten to the stable opt symlink" {
  # Simulate a Homebrew tree: bin lives in libexec/tools, and opt/<name> is the
  # stable symlink Homebrew keeps pointing at the current version.
  cellar="$BATS_TEST_TMPDIR/brew/Cellar/codex-accounts/9.9.9"
  mkdir -p "$cellar/libexec" "$BATS_TEST_TMPDIR/brew/opt"
  cp -R "$REPO_ROOT/lib" "$REPO_ROOT/shell" "$cellar/libexec/"
  cp -R "$REPO_ROOT/bin" "$cellar/libexec/tools"
  ln -s "$cellar" "$BATS_TEST_TMPDIR/brew/opt/codex-accounts"

  run "$cellar/libexec/tools/codex-switch" shell-init --print
  [ "$status" -eq 0 ]
  [[ "$output" == *"/opt/codex-accounts/libexec/shell/codex-accounts.sh" ]]
  [[ "$output" != *"9.9.9"* ]]
}

@test "the rc line written from a Cellar path survives a version change" {
  cellar="$BATS_TEST_TMPDIR/brew/Cellar/codex-accounts/9.9.9"
  mkdir -p "$cellar/libexec" "$BATS_TEST_TMPDIR/brew/opt"
  cp -R "$REPO_ROOT/lib" "$REPO_ROOT/shell" "$cellar/libexec/"
  cp -R "$REPO_ROOT/bin" "$cellar/libexec/tools"
  ln -s "$cellar" "$BATS_TEST_TMPDIR/brew/opt/codex-accounts"

  "$cellar/libexec/tools/codex-switch" shell-init --rc "$RC" >/dev/null
  grep -q "/opt/codex-accounts/libexec" "$RC"
  ! grep -q "9.9.9" "$RC"

  # A new version arrives and opt/ is repointed; the rc line must still resolve.
  newcellar="$BATS_TEST_TMPDIR/brew/Cellar/codex-accounts/10.0.0"
  mkdir -p "$newcellar/libexec"
  cp -R "$REPO_ROOT/shell" "$newcellar/libexec/"
  rm "$BATS_TEST_TMPDIR/brew/opt/codex-accounts"
  ln -s "$newcellar" "$BATS_TEST_TMPDIR/brew/opt/codex-accounts"

  snippet=$(grep -o '"[^"]*codex-accounts.sh"' "$RC" | tr -d '"')
  [ -r "$snippet" ]
}

@test "a source install keeps its own path" {
  run "$REPO_ROOT/bin/codex-switch" shell-init --print
  [ "$status" -eq 0 ]
  [ "$output" = "$REPO_ROOT/shell/codex-accounts.sh" ]
}
