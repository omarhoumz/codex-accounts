#!/usr/bin/env bats
#
# install.sh roundtrip: install into a scratch prefix, use the installed tools
# through their symlinks, then uninstall and confirm nothing is left behind.

load helper

setup() {
  setup_env
  PREFIX="$BATS_TEST_TMPDIR/bin"
  export PREFIX
  INSTALL="$REPO_ROOT/install.sh"
  export INSTALL
  stub_codex 0
}

@test "help is printed for -h" {
  run "$INSTALL" -h
  [ "$status" -eq 0 ]
  [[ "$output" == *"install codex-accounts"* ]]
}

@test "unknown options are rejected" {
  run "$INSTALL" --nope
  [ "$status" -eq 1 ]
  [[ "$output" == *"unknown option"* ]]
}

@test "install creates both tools as symlinks" {
  run "$INSTALL" --prefix "$PREFIX"
  [ "$status" -eq 0 ]
  [ -L "$PREFIX/codex-switch" ]
  [ -L "$PREFIX/codex-run" ]
}

@test "install creates the prefix directory if it is missing" {
  deep="$BATS_TEST_TMPDIR/a/b/c"
  run "$INSTALL" --prefix "$deep"
  [ "$status" -eq 0 ]
  [ -L "$deep/codex-switch" ]
}

@test "--prefix=DIR form works too" {
  run "$INSTALL" "--prefix=$PREFIX"
  [ "$status" -eq 0 ]
  [ -L "$PREFIX/codex-run" ]
}

@test "the installed tool finds its library through the symlink" {
  # The scripts source ../lib/common.sh relative to their real path, which only
  # works if they resolve the install symlink first.
  "$INSTALL" --prefix "$PREFIX"
  run "$PREFIX/codex-switch" --version
  [ "$status" -eq 0 ]
  [[ "$output" == *"codex-switch"* ]]
}

@test "the installed tool works end to end" {
  "$INSTALL" --prefix "$PREFIX"
  fixture_chatgpt "$CODEX_LIVE_HOME/auth.json"

  run "$PREFIX/codex-switch" save personal
  [ "$status" -eq 0 ]

  run "$PREFIX/codex-switch" which
  [ "$status" -eq 0 ]
  [ "$output" = "personal" ]
}

@test "installing twice is idempotent" {
  "$INSTALL" --prefix "$PREFIX"
  run "$INSTALL" --prefix "$PREFIX"
  [ "$status" -eq 0 ]
  [ -L "$PREFIX/codex-switch" ]
}

@test "install refuses to clobber an unrelated regular file" {
  mkdir -p "$PREFIX"
  printf 'not ours\n' > "$PREFIX/codex-switch"
  run "$INSTALL" --prefix "$PREFIX"
  [ "$status" -eq 1 ]
  [[ "$output" == *"not a symlink"* ]]
  grep -q "not ours" "$PREFIX/codex-switch"
}

@test "install refuses to clobber a symlink owned by something else" {
  mkdir -p "$PREFIX"
  printf '#!/bin/sh\n' > "$BATS_TEST_TMPDIR/other-tool"
  ln -s "$BATS_TEST_TMPDIR/other-tool" "$PREFIX/codex-run"
  run "$INSTALL" --prefix "$PREFIX"
  [ "$status" -eq 1 ]
  [[ "$output" == *"already links to"* ]]
}

@test "install warns when the prefix is not on PATH" {
  run env PATH="/usr/bin:/bin" "$INSTALL" --prefix "$PREFIX"
  [ "$status" -eq 0 ]
  [[ "$output" == *"not on your PATH"* ]]
}

@test "install succeeds and warns when codex is absent" {
  # Installing the manager must not require the thing it manages.
  run env PATH="/usr/bin:/bin" "$INSTALL" --prefix "$PREFIX"
  [ "$status" -eq 0 ]
  [[ "$output" == *"codex itself is not installed"* ]]
  [ -L "$PREFIX/codex-switch" ]
}

@test "uninstall removes both links" {
  "$INSTALL" --prefix "$PREFIX"
  run "$INSTALL" --prefix "$PREFIX" --uninstall
  [ "$status" -eq 0 ]
  [ ! -e "$PREFIX/codex-switch" ]
  [ ! -e "$PREFIX/codex-run" ]
}

@test "uninstall keeps saved accounts" {
  "$INSTALL" --prefix "$PREFIX"
  fixture_chatgpt "$CODEX_LIVE_HOME/auth.json"
  "$PREFIX/codex-switch" save personal

  "$INSTALL" --prefix "$PREFIX" --uninstall
  [ -f "$CODEX_ACCOUNTS_DIR/personal/auth.json" ]
}

@test "uninstall leaves symlinks it does not own" {
  mkdir -p "$PREFIX"
  printf '#!/bin/sh\n' > "$BATS_TEST_TMPDIR/other-tool"
  ln -s "$BATS_TEST_TMPDIR/other-tool" "$PREFIX/codex-run"

  run "$INSTALL" --prefix "$PREFIX" --uninstall
  [ "$status" -eq 0 ]
  [ -L "$PREFIX/codex-run" ]
  [[ "$output" == *"points outside this repo"* ]]
}

@test "uninstall on a clean prefix is harmless" {
  run "$INSTALL" --prefix "$PREFIX" --uninstall
  [ "$status" -eq 0 ]
  [[ "$output" == *"nothing to uninstall"* ]]
}
