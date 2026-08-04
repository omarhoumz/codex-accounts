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
