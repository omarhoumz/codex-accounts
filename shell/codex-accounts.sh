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
