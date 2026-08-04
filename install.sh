#!/usr/bin/env bash
#
# install.sh - link codex-switch and codex-run into a bin directory on PATH.
#
# Symlinks rather than copies, so `git pull` updates the installed tools and the
# scripts can still find ../lib/common.sh relative to their real location.
#
#   ./install.sh                      install to ~/.local/bin
#   ./install.sh --prefix /usr/local/bin
#   ./install.sh --uninstall          remove the links this script created

set -eu

PREFIX="${PREFIX:-$HOME/.local/bin}"
ACTION="install"
TOOLS="codex-accounts codex-switch codex-run"
SHELL_INIT=0
RCFILE=""

repo="$(cd "$(dirname "$0")" && pwd -P)"

if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
  C_RESET=$'\033[0m'; C_DIM=$'\033[2m'; C_BOLD=$'\033[1m'
  C_RED=$'\033[31m'; C_GREEN=$'\033[32m'; C_YELLOW=$'\033[33m'
else
  C_RESET=''; C_DIM=''; C_BOLD=''; C_RED=''; C_GREEN=''; C_YELLOW=''
fi

die()  { printf '%serror:%s %s\n' "$C_RED" "$C_RESET" "$*" >&2; exit 1; }
warn() { printf '%swarning:%s %s\n' "$C_YELLOW" "$C_RESET" "$*" >&2; }

usage() {
  cat <<EOF
${C_BOLD}install.sh${C_RESET} - install codex-accounts

USAGE
  ./install.sh [--prefix DIR] [--shell-init] [--uninstall]

OPTIONS
  --prefix DIR   Where to link the tools (default: \$HOME/.local/bin)
  --shell-init   Also add the shell integration to your shell rc file
  --rc FILE      Which rc file --shell-init edits (default: detected from \$SHELL)
  --uninstall    Remove links, and the shell integration block if present
  -h, --help     Show this help

The shell integration is OPTIONAL. Without it the tools still detect a
credential that a bare 'codex login' has broken, and refuse to launch Codex with
it. With it, that login is intercepted so the breakage cannot happen in the first
place. See "A bare codex login is the trap" in the README.

Uninstalling removes only symlinks that point back into this repository, and
never touches ~/.codex-accounts - your saved credentials survive it.
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --prefix)    shift; [ $# -gt 0 ] || die "--prefix needs a directory"; PREFIX="$1" ;;
    --prefix=*)  PREFIX="${1#--prefix=}" ;;
    --rc)        shift; [ $# -gt 0 ] || die "--rc needs a file"; RCFILE="$1" ;;
    --rc=*)      RCFILE="${1#--rc=}" ;;
    --shell-init|--with-shell-integration) SHELL_INIT=1 ;;
    --uninstall) ACTION="uninstall" ;;
    -h|--help)   usage; exit 0 ;;
    *)           die "unknown option: $1" ;;
  esac
  shift
done

# Resolve a symlink chain without `readlink -f`, absent on stock macOS.
resolve_path() {
  t="$1"; g=0
  while [ -L "$t" ]; do
    g=$((g + 1)); [ "$g" -gt 40 ] && { printf '%s\n' "$t"; return; }
    l=$(readlink "$t")
    case "$l" in
      /*) t="$l" ;;
      *)  t="$(dirname "$t")/$l" ;;
    esac
  done
  printf '%s\n' "$t"
}

do_install() {
  for tool in $TOOLS; do
    [ -f "$repo/bin/$tool" ] || die "missing $repo/bin/$tool - is this the repo root?"
  done

  mkdir -p "$PREFIX" || die "cannot create $PREFIX"
  chmod +x "$repo/bin/"* 2>/dev/null || true

  for tool in $TOOLS; do
    target="$PREFIX/$tool"

    # Refuse to clobber an unrelated file; replacing our own link is fine.
    if [ -e "$target" ] && [ ! -L "$target" ]; then
      die "$target exists and is not a symlink - remove it first"
    fi
    if [ -L "$target" ]; then
      existing="$(resolve_path "$target")"
      case "$existing" in
        "$repo"/*) ;;
        *) die "$target already links to $existing - remove it first" ;;
      esac
    fi

    ln -sfn "$repo/bin/$tool" "$target" || die "cannot link $target"
    printf '%sinstalled%s %s %s->%s %s/bin/%s\n' \
      "$C_GREEN" "$C_RESET" "$target" "$C_DIM" "$C_RESET" "$repo" "$tool"
  done

  case ":$PATH:" in
    *":$PREFIX:"*) ;;
    *)
      warn "$PREFIX is not on your PATH"
      # $PATH must stay literal here - it is a line for the user to copy, not to expand now.
      # shellcheck disable=SC2016
      printf '  add this to your shell profile:\n\n    export PATH="%s:$PATH"\n\n' "$PREFIX" ;;
  esac

  command -v codex >/dev/null 2>&1 || \
    warn "codex itself is not installed - 'brew install codex' (the tools install fine without it)"

  # Strongly recommended rather than automatic: it defines a shell function, so
  # it belongs in a file the user controls, not appended to their rc by a script.
  if [ "$SHELL_INIT" -eq 1 ]; then
    printf '\n'
    # Delegated, not reimplemented: `codex-switch shell-init` is what brew users
    # run too, so there is exactly one implementation to keep correct.
    if [ -n "$RCFILE" ]; then
      "$repo/bin/codex-switch" shell-init --rc "$RCFILE"
    else
      "$repo/bin/codex-switch" shell-init
    fi
  else
    printf '\n%sOptional but recommended%s - intercept a bare '\''codex login'\'':\n\n' \
      "$C_BOLD" "$C_RESET"
    printf '    ./install.sh --shell-init\n\n'
    printf '  %sor at any time:  codex-switch shell-init%s\n' "$C_DIM" "$C_RESET"
    printf '  %swithout it the tools still refuse to launch Codex with a credential a\n' "$C_DIM"
    printf '  login has broken - they just cannot stop the login itself.%s\n' "$C_RESET"
  fi

  printf '\nnext: %scodex-switch --help%s\n' "$C_BOLD" "$C_RESET"
}

do_uninstall() {
  removed=0
  for tool in $TOOLS; do
    target="$PREFIX/$tool"
    [ -L "$target" ] || continue

    # Only remove links that belong to this repo; leave anything else alone.
    existing="$(resolve_path "$target")"
    case "$existing" in
      "$repo"/*)
        rm -f "$target"
        printf '%sremoved%s %s\n' "$C_GREEN" "$C_RESET" "$target"
        removed=$((removed + 1)) ;;
      *)
        warn "left $target alone (points outside this repo: $existing)" ;;
    esac
  done

  # Same delegation as install: one implementation, both directions.
  if [ -x "$repo/bin/codex-switch" ]; then
    # --only-mine: do not disarm an integration provided by another install
    # (a Homebrew copy, typically) just because this one is going away.
    if [ -n "$RCFILE" ]; then
      "$repo/bin/codex-switch" shell-init --remove --only-mine --rc "$RCFILE" || true
    else
      "$repo/bin/codex-switch" shell-init --remove --only-mine || true
    fi
  fi

  if [ "$removed" -eq 0 ]; then
    printf 'nothing to uninstall in %s\n' "$PREFIX"
  else
    printf '\n%ssaved accounts in ~/.codex-accounts were left untouched%s\n' "$C_DIM" "$C_RESET"
  fi
}

case "$ACTION" in
  install)   do_install ;;
  uninstall) do_uninstall ;;
esac
