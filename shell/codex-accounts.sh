# shellcheck shell=bash
#
# codex-accounts shell integration - source this from ~/.zshrc or ~/.bashrc
#
#   source ~/git/codex-accounts/shell/codex-accounts.sh
#
# Wraps `codex` so that a bare `codex login` cannot quietly break your accounts.
#
# WHY THIS EXISTS
#
# When an account is active, ~/.codex/auth.json is a symlink into the account
# store. `codex login` writes THROUGH that symlink, so signing in as one account
# overwrites a different account's stored credential - and the login itself
# invalidates, server-side, the token of whichever account you signed in as.
# Two accounts break at once, silently, and the failure surfaces later as:
#
#   MCP client for `codex_apps` failed to start: HTTP 401 token_invalidated
#
# codex-switch can detect that afterwards, but only this wrapper prevents it.
#
# WHAT IS INTERCEPTED
#
#   codex login          -> redirected to codex-switch login / relogin
#   codex logout         -> redirected (it clears the active symlink's target)
#   codex login status   -> allowed, it is read-only
#   everything else      -> passed through untouched
#
# The wrapper stays out of the way until you actually have saved accounts, so a
# machine with no store behaves exactly like plain Codex.
#
# TO BYPASS DELIBERATELY
#
#   command codex login        # shell builtin, skips the function

# ---------------------------------------------------------------------------
# Completions
#
# Loaded here as well as installed by the Homebrew formula, because a
# from-source install has nowhere standard to put them. Completing account
# names is the part that actually saves typing:
#
#   codex-switch use <TAB>   ->  personal  work
# ---------------------------------------------------------------------------

_codex_accounts_load_completions() {
  # This file's own path: bash exposes BASH_SOURCE, and zsh sets $0 to the
  # sourced file. Deliberately no zsh-only expansions, so the file stays
  # parseable as bash for linting.
  _ca_src="$0"
  if [ -n "${BASH_SOURCE:-}" ]; then
    _ca_src="${BASH_SOURCE[0]}"
  fi

  _ca_dir=$(cd "$(dirname "$_ca_src")/../completions" 2>/dev/null && pwd -P) || _ca_dir=""
  if [ -z "$_ca_dir" ]; then
    unset _ca_src _ca_dir
    return 0
  fi

  if [ -n "${ZSH_VERSION:-}" ]; then
    # Put the directory on fpath, guarded so re-sourcing an rc file cannot grow
    # fpath without bound.
    case ":${fpath[*]}:" in
      *":$_ca_dir:"*) ;;
      *) fpath=("$_ca_dir" "${fpath[@]}") ;;
    esac
    # If compinit has already run, register now; otherwise fpath is enough.
    if command -v compdef >/dev/null 2>&1; then
      autoload -Uz _codex-accounts 2>/dev/null || true
      compdef _codex-accounts codex-accounts codex-switch codex-run 2>/dev/null || true
    fi
  elif [ -n "${BASHVERSION:-${BASH_VERSION:-}}" ] && [ -r "$_ca_dir/codex-accounts.bash" ]; then
    # shellcheck source=../completions/codex-accounts.bash
    . "$_ca_dir/codex-accounts.bash"
  fi

  unset _ca_src _ca_dir
}

_codex_accounts_load_completions

# ---------------------------------------------------------------------------
# The codex wrapper
# ---------------------------------------------------------------------------

codex() {
  # No account store yet: nothing to protect, behave like plain codex.
  if [ ! -d "${CODEX_ACCOUNTS_DIR:-$HOME/.codex-accounts}" ]; then
    command codex "$@"
    return
  fi

  case "${1:-}" in
    login)
      # `codex login status` only reads; an actual sign-in is the dangerous one.
      if [ "${2:-}" != "status" ]; then
        printf 'codex login is managed by codex-accounts.\n\n' >&2
        printf '  new account:            codex-switch login <name>\n' >&2
        printf '  refresh an existing:    codex-switch relogin <name>\n' >&2
        printf '  check who you are:      codex login status\n\n' >&2
        printf 'Signing in here would write through the active symlink and\n' >&2
        printf 'overwrite another account. To do it anyway: command codex login\n' >&2
        return 1
      fi
      ;;
    logout)
      printf 'codex logout is managed by codex-accounts.\n\n' >&2
      printf '  it clears the credential of whichever account is active\n' >&2
      printf '  to replace an account credential:  codex-switch relogin <name>\n' >&2
      printf '  to stop using the manager:         codex-switch restore\n\n' >&2
      printf 'To do it anyway: command codex logout\n' >&2
      return 1
      ;;
  esac

  command codex "$@"
}
