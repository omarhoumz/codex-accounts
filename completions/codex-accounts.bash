# bash completion for codex-accounts, codex-switch and codex-run.
#
# shellcheck shell=bash
#
# Source this, or let the shell integration do it. Account names are read live
# from the store via `codex-switch list --names`.
#
# No `mapfile`: it arrived in bash 4.0 and macOS still ships 3.2, which is the
# version this project targets. Candidates are collected with a read loop.

_codex_accounts_names() {
  codex-switch list --names 2>/dev/null
}

# _ca_reply <space-separated candidates> <current word>
_ca_reply() {
  COMPREPLY=()
  while IFS= read -r _ca_line; do
    [ -n "$_ca_line" ] && COMPREPLY[${#COMPREPLY[@]}]="$_ca_line"
  done < <(compgen -W "$1" -- "$2")
}

_ca_reply_files() {
  COMPREPLY=()
  while IFS= read -r _ca_line; do
    [ -n "$_ca_line" ] && COMPREPLY[${#COMPREPLY[@]}]="$_ca_line"
  done < <(compgen -f -- "$1")
}

_codex_accounts_complete() {
  local cur prev cmd verb verbs
  cur=${COMP_WORDS[COMP_CWORD]}
  prev=${COMP_WORDS[COMP_CWORD-1]}
  cmd=${COMP_WORDS[0]##*/}

  verbs="login relogin save use list which check repair rm restore shell-init help --help --version"
  [ "$cmd" = "codex-accounts" ] && verbs="$verbs run"

  # codex-run takes the account first, then hands everything to codex.
  if [ "$cmd" = "codex-run" ]; then
    if [ "$COMP_CWORD" -eq 1 ]; then
      _ca_reply "$(_codex_accounts_names) --list --init --help --version" "$cur"
    fi
    return
  fi

  if [ "$COMP_CWORD" -eq 1 ]; then
    _ca_reply "$verbs" "$cur"
    return
  fi

  verb=${COMP_WORDS[1]}

  # codex-accounts run <account> ...
  if [ "$cmd" = "codex-accounts" ] && [ "$verb" = "run" ]; then
    if [ "$COMP_CWORD" -eq 2 ]; then
      _ca_reply "$(_codex_accounts_names)" "$cur"
    fi
    return
  fi

  case $verb in
    use|relogin|check|rm)
      if [ "$COMP_CWORD" -eq 2 ]; then
        _ca_reply "$(_codex_accounts_names)" "$cur"
      else
        case $verb in
          use)   _ca_reply "--force" "$cur" ;;
          check) _ca_reply "--deep" "$cur" ;;
          rm)    _ca_reply "--yes --force" "$cur" ;;
        esac
      fi
      ;;
    login|save)
      [ "$COMP_CWORD" -gt 2 ] && _ca_reply "--force" "$cur"
      ;;
    repair)
      _ca_reply "--yes" "$cur"
      ;;
    list)
      _ca_reply "--names" "$cur"
      ;;
    shell-init)
      if [ "$prev" = "--rc" ]; then
        _ca_reply_files "$cur"
      else
        _ca_reply "--remove --rc --print --only-mine" "$cur"
      fi
      ;;
  esac
}

complete -F _codex_accounts_complete codex-accounts
complete -F _codex_accounts_complete codex-switch
complete -F _codex_accounts_complete codex-run
