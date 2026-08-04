# shellcheck shell=bash
#
# Shared helpers for codex-switch and codex-run.
#
# Sourced, never executed. Targets bash 3.2 (the version macOS still ships), so:
# no associative arrays, no ${var,,}, no `readlink -f`.
#
# Values defined here are consumed by the scripts that source this file, so a
# lint pass over the library alone cannot see them being used.
# shellcheck disable=SC2034

CODEX_ACCOUNTS_VERSION="0.1.4"

# The live Codex state directory. Respects a CODEX_HOME the user already exports,
# so codex-switch operates on the home Codex actually reads.
: "${CODEX_LIVE_HOME:=${CODEX_HOME:-$HOME/.codex}}"

# Where saved accounts live. Overridable, which is what makes the test suite able
# to run against a scratch directory instead of the real one.
: "${CODEX_ACCOUNTS_DIR:=$HOME/.codex-accounts}"

CODEX_CURRENT_MARKER="$CODEX_ACCOUNTS_DIR/.current"
CODEX_LIVE_AUTH="$CODEX_LIVE_HOME/auth.json"
CODEX_LIVE_CONFIG="$CODEX_LIVE_HOME/config.toml"

# ---------------------------------------------------------------------------
# Output
# ---------------------------------------------------------------------------

# Colour only when stdout is a terminal, so piped output stays clean.
if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
  C_RESET=$'\033[0m'; C_DIM=$'\033[2m'; C_BOLD=$'\033[1m'
  C_RED=$'\033[31m'; C_GREEN=$'\033[32m'; C_YELLOW=$'\033[33m'
else
  C_RESET=''; C_DIM=''; C_BOLD=''; C_RED=''; C_GREEN=''; C_YELLOW=''
fi

info() { printf '%s\n' "$*"; }
warn() { printf '%swarning:%s %s\n' "$C_YELLOW" "$C_RESET" "$*" >&2; }
die()  { printf '%serror:%s %s\n' "$C_RED" "$C_RESET" "$*" >&2; exit 1; }

# ---------------------------------------------------------------------------
# Version
# ---------------------------------------------------------------------------

# Report our version, then the Codex it is driving.
#
# Codex's version matters: what these tools do depends on how Codex stores and
# rotates credentials, which was verified against a specific release. Anyone
# reporting a problem needs both numbers, so neither should have to be asked for.
#
# Our version stays on the first line, so `--version | head -1` and awk '{print $2}'
# keep working.
print_version() {
  printf '%s %s\n' "$1" "$CODEX_ACCOUNTS_VERSION"

  if ! command -v codex >/dev/null 2>&1; then
    printf 'codex not installed\n'
    return 0
  fi

  # `codex --version` prints "codex-cli X.Y.Z"; report just the number.
  _pv_raw=$(codex --version 2>/dev/null | head -1) || _pv_raw=""
  if [ -n "$_pv_raw" ]; then
    printf 'codex %s\n' "${_pv_raw##* }"
  else
    printf 'codex version unknown\n'
  fi
}

# ---------------------------------------------------------------------------
# Paths
# ---------------------------------------------------------------------------

# Resolve a symlink chain to its final target. Replaces `readlink -f`, which
# stock macOS does not have.
resolve_path() {
  _rp_target="$1"
  _rp_guard=0
  while [ -L "$_rp_target" ]; do
    # A runaway loop here would hang the script, so cap the depth.
    _rp_guard=$((_rp_guard + 1))
    [ "$_rp_guard" -gt 40 ] && die "symlink loop while resolving: $1"
    _rp_link=$(readlink "$_rp_target")
    case "$_rp_link" in
      /*) _rp_target="$_rp_link" ;;
      *)  _rp_target="$(dirname "$_rp_target")/$_rp_link" ;;
    esac
  done
  printf '%s\n' "$_rp_target"
}

account_dir()  { printf '%s\n' "$CODEX_ACCOUNTS_DIR/$1"; }
account_auth() { printf '%s\n' "$CODEX_ACCOUNTS_DIR/$1/auth.json"; }

# ---------------------------------------------------------------------------
# Validation
# ---------------------------------------------------------------------------

# Account names become path segments, so anything containing a slash or a dot
# could escape the store. Allow only characters that cannot traverse.
validate_name() {
  case "$1" in
    '') die "account name cannot be empty" ;;
    -*) die "account name cannot start with '-': $1" ;;
  esac
  case "$1" in
    *[!A-Za-z0-9_-]*)
      die "invalid account name: '$1' (allowed: letters, digits, '-', '_')" ;;
  esac
}

account_exists() { [ -d "$(account_dir "$1")" ]; }

require_account() {
  account_exists "$1" && return 0
  printf '%serror:%s no such account: %s\n' "$C_RED" "$C_RESET" "$1" >&2
  if [ -n "$(list_accounts)" ]; then
    printf 'known accounts: %s\n' "$(list_accounts | tr '\n' ' ')" >&2
  else
    printf "no accounts saved yet - run 'codex-switch login <name>'\n" >&2
  fi
  exit 1
}

list_accounts() {
  [ -d "$CODEX_ACCOUNTS_DIR" ] || return 0
  for _la_entry in "$CODEX_ACCOUNTS_DIR"/*; do
    [ -d "$_la_entry" ] || continue
    basename "$_la_entry"
  done
}

# ---------------------------------------------------------------------------
# JSON reading
#
# jq and python3 are both common but neither is guaranteed, so field access
# degrades through three backends. The grep fallback is deliberately narrow: it
# only ever looks for specific keys in a file we wrote ourselves.
#
# Every reader below MUST exit 0, even on a corrupt file. jq exits 5 on a parse
# error, and under `set -e` a plain `x=$(reader f)` assignment inherits that and
# kills the caller before it can report anything - which is exactly how a
# corrupt auth.json turned into a silent exit 5 instead of an error message.
# Hence the `|| true` on every backend call: absence of a field is a value here,
# not a failure.
# ---------------------------------------------------------------------------

_json_backend() {
  if command -v jq >/dev/null 2>&1; then printf 'jq\n'
  elif command -v python3 >/dev/null 2>&1; then printf 'python3\n'
  else printf 'grep\n'
  fi
}

# Is the file parseable JSON? With the grep backend we cannot know, so we answer
# "yes" rather than reject a file that is probably fine.
json_valid() {
  case "$(_json_backend)" in
    jq)      jq -e . "$1" >/dev/null 2>&1 ;;
    python3) python3 -c 'import json,sys; json.load(open(sys.argv[1]))' "$1" >/dev/null 2>&1 ;;
    grep)    [ -s "$1" ] ;;
  esac
}

# Read the OAuth access token (ChatGPT sign-in) from an auth.json.
auth_access_token() {
  case "$(_json_backend)" in
    jq)
      jq -r '(.tokens.access_token // .access_token // "")' "$1" 2>/dev/null || true ;;
    python3)
      python3 -c '
import json,sys
try: d = json.load(open(sys.argv[1]))
except Exception: sys.exit(0)
if not isinstance(d, dict): sys.exit(0)
t = d.get("tokens") or {}
v = (t.get("access_token") if isinstance(t, dict) else None) or d.get("access_token") or ""
print(v)' "$1" 2>/dev/null || true ;;
    grep)
      grep -o '"access_token"[[:space:]]*:[[:space:]]*"[^"]*"' "$1" 2>/dev/null \
        | head -1 | sed 's/.*:[[:space:]]*"//; s/"$//' ;;
  esac
}

# Read the API key (API-key sign-in) from an auth.json.
auth_api_key() {
  case "$(_json_backend)" in
    jq)
      jq -r '(.OPENAI_API_KEY // "")' "$1" 2>/dev/null || true ;;
    python3)
      python3 -c '
import json,sys
try: d = json.load(open(sys.argv[1]))
except Exception: sys.exit(0)
print((d.get("OPENAI_API_KEY") or "") if isinstance(d, dict) else "")' "$1" 2>/dev/null || true ;;
    grep)
      grep -o '"OPENAI_API_KEY"[[:space:]]*:[[:space:]]*"[^"]*"' "$1" 2>/dev/null \
        | head -1 | sed 's/.*:[[:space:]]*"//; s/"$//' ;;
  esac
}

# The ChatGPT account a credential belongs to. Empty for API-key credentials,
# which carry no identity at all.
#
# This is the field that makes rotation tractable: two files with the same
# account_id are two copies of one server-side session, and only the newest can
# still be valid.
auth_account_id() {
  case "$(_json_backend)" in
    jq)
      jq -r '(.tokens.account_id // "")' "$1" 2>/dev/null || true ;;
    python3)
      python3 -c '
import json,sys
try: d = json.load(open(sys.argv[1]))
except Exception: sys.exit(0)
if not isinstance(d, dict): sys.exit(0)
t = d.get("tokens")
print((t.get("account_id") or "") if isinstance(t, dict) else "")' "$1" 2>/dev/null || true ;;
    grep)
      grep -o '"account_id"[[:space:]]*:[[:space:]]*"[^"]*"' "$1" 2>/dev/null \
        | head -1 | sed 's/.*:[[:space:]]*"//; s/"$//' ;;
  esac
}

# When the credential was last issued or refreshed. An ISO-8601 string, so plain
# string comparison orders it correctly.
auth_last_refresh() {
  case "$(_json_backend)" in
    jq)
      jq -r '(.last_refresh // "")' "$1" 2>/dev/null || true ;;
    python3)
      python3 -c '
import json,sys
try: d = json.load(open(sys.argv[1]))
except Exception: sys.exit(0)
print((d.get("last_refresh") or "") if isinstance(d, dict) else "")' "$1" 2>/dev/null || true ;;
    grep)
      grep -o '"last_refresh"[[:space:]]*:[[:space:]]*"[^"]*"' "$1" 2>/dev/null \
        | head -1 | sed 's/.*:[[:space:]]*"//; s/"$//' ;;
  esac
}

# Which saved account holds a given account_id, if any.
account_for_id() {
  [ -n "$1" ] || return 1
  for _afi_name in $(list_accounts); do
    _afi_auth=$(account_auth "$_afi_name")
    [ -f "$_afi_auth" ] || continue
    if [ "$(auth_account_id "$_afi_auth")" = "$1" ]; then
      printf '%s\n' "$_afi_name"
      return 0
    fi
  done
  return 1
}

# Which sign-in an auth.json represents: chatgpt, apikey, or unknown.
#
# Codex writes an explicit "auth_mode" field, but it is not guaranteed to be
# present in every version, so fall back to inferring from which credential
# is actually there.
auth_mode() {
  [ -f "$1" ] || { printf 'none\n'; return; }
  if [ -n "$(auth_access_token "$1")" ]; then printf 'chatgpt\n'
  elif [ -n "$(auth_api_key "$1")" ]; then printf 'apikey\n'
  else printf 'unknown\n'
  fi
}

# ---------------------------------------------------------------------------
# Health check
#
# Three tiers, because the obvious check is wrong. Grepping for "access_token"
# rejects a valid API-key account, whose auth.json is just
# {"auth_mode":"apikey","OPENAI_API_KEY":"sk-..."} with no token field at all.
#
#   1. file present and non-empty
#   2. parses as JSON
#   3. carries EITHER an access token OR an API key
#
# `--deep` adds the authoritative check, `codex login status`, which is the only
# way to know a credential is actually still valid. It needs the network.
# ---------------------------------------------------------------------------

# Prints a status word and returns 0 only for "ok".
health_status() {
  _hs_file="$1"
  [ -e "$_hs_file" ] || { printf 'missing\n'; return 1; }
  [ -s "$_hs_file" ] || { printf 'empty\n'; return 1; }
  json_valid "$_hs_file" || { printf 'invalid-json\n'; return 1; }
  if [ -n "$(auth_access_token "$_hs_file")" ] || [ -n "$(auth_api_key "$_hs_file")" ]; then
    printf 'ok\n'; return 0
  fi
  printf 'no-credential\n'; return 1
}

# Ask Codex itself whether the account's credential still works.
health_deep() {
  _hd_dir="$1"
  command -v codex >/dev/null 2>&1 || { printf 'codex-missing\n'; return 1; }
  if CODEX_HOME="$_hd_dir" codex login status >/dev/null 2>&1; then
    printf 'authenticated\n'; return 0
  fi
  printf 'unauthenticated\n'; return 1
}

# Turn a status word into something a human can act on.
health_explain() {
  case "$1" in
    ok)              printf 'credential present\n' ;;
    missing)         printf 'auth.json does not exist\n' ;;
    empty)           printf 'auth.json is empty\n' ;;
    invalid-json)    printf 'auth.json is not valid JSON (corrupted?)\n' ;;
    no-credential)   printf 'auth.json has neither an access token nor an API key\n' ;;
    authenticated)   printf 'Codex accepts this credential\n' ;;
    unauthenticated) printf 'Codex rejects this credential - log in again\n' ;;
    codex-missing)   printf 'codex is not installed, cannot verify\n' ;;
    *)               printf '%s\n' "$1" ;;
  esac
}

# ---------------------------------------------------------------------------
# Permissions
#
# Codex writes auth.json as 0644 - world-readable credentials. Re-tighten on
# every write rather than trusting it to have been done once at save time.
# ---------------------------------------------------------------------------

# Both are best-effort: a store on a filesystem without POSIX permissions (a
# mounted volume, some containers) should not abort the whole operation.
harden_file() {
  [ -f "$1" ] || return 0
  chmod 600 "$1" 2>/dev/null || true
}

harden_dir() {
  [ -d "$1" ] || return 0
  chmod 700 "$1" 2>/dev/null || true
}

ensure_store() {
  if [ ! -d "$CODEX_ACCOUNTS_DIR" ]; then
    mkdir -p "$CODEX_ACCOUNTS_DIR" || die "cannot create store: $CODEX_ACCOUNTS_DIR"
  fi
  harden_dir "$CODEX_ACCOUNTS_DIR"
}

# ---------------------------------------------------------------------------
# Active-account tracking
# ---------------------------------------------------------------------------

# Which account the live auth.json is physically linked to, if any.
#
# This is the load-bearing one for anything that must not act on a stale belief:
# it reports only what the filesystem says right now. After `codex logout &&
# codex login` the live auth.json is a fresh regular file, so this correctly
# reports nothing even while the marker still names the previous account.
linked_account() {
  [ -L "$CODEX_LIVE_AUTH" ] || return 1
  _la_target=$(resolve_path "$CODEX_LIVE_AUTH")
  case "$_la_target" in
    "$CODEX_ACCOUNTS_DIR"/*)
      _la_rel=${_la_target#"$CODEX_ACCOUNTS_DIR"/}
      printf '%s\n' "${_la_rel%%/*}"
      return 0 ;;
  esac
  return 1
}

# The marker file records intent; the symlink records reality. Prefer reality,
# so an out-of-band change to ~/.codex/auth.json cannot make us lie.
current_account() {
  if _ca_linked=$(linked_account); then
    printf '%s\n' "$_ca_linked"
    return 0
  fi
  # Not a store symlink: fall back to the marker, but only if it still names a
  # real account.
  if [ -f "$CODEX_CURRENT_MARKER" ]; then
    _ca_marked=$(cat "$CODEX_CURRENT_MARKER" 2>/dev/null)
    if [ -n "$_ca_marked" ] && account_exists "$_ca_marked"; then
      printf '%s\n' "$_ca_marked"
      return 0
    fi
  fi
  return 1
}

set_current() {
  ensure_store
  printf '%s\n' "$1" > "$CODEX_CURRENT_MARKER"
}

clear_current() { rm -f "$CODEX_CURRENT_MARKER"; }

# ---------------------------------------------------------------------------
# Safety interlocks
# ---------------------------------------------------------------------------

# A running Codex holds its own view of the credential and rewrites auth.json on
# token refresh, which would undo a switch made underneath it.
codex_is_running() {
  command -v pgrep >/dev/null 2>&1 || return 1
  pgrep -x codex >/dev/null 2>&1
}

# The pids holding things up. Without this the refusal says "quit it first" and
# leaves you hunting - and it is not always an interactive session: a lingering
# `codex mcp-server`, an orphaned child or the desktop app all match.
codex_running_pids() {
  command -v pgrep >/dev/null 2>&1 || return 0
  pgrep -x codex 2>/dev/null | tr '\n' ' '
}

require_codex_installed() {
  command -v codex >/dev/null 2>&1 && return 0
  die "codex is not installed or not on PATH
  install it with:  brew install codex
  or see:           https://github.com/openai/codex"
}

# Back up a real (non-symlink) live auth.json before we replace it with a
# symlink. Runs once for the canonical .bak, plus a timestamped copy every time,
# so a second save can never destroy the first backup.
backup_live_auth() {
  [ -f "$CODEX_LIVE_AUTH" ] || return 0
  [ -L "$CODEX_LIVE_AUTH" ] && return 0

  if [ ! -e "$CODEX_LIVE_AUTH.bak" ]; then
    cp -p "$CODEX_LIVE_AUTH" "$CODEX_LIVE_AUTH.bak" || die "backup failed"
    harden_file "$CODEX_LIVE_AUTH.bak"
    info "${C_DIM}backed up original -> $CODEX_LIVE_AUTH.bak${C_RESET}"
  fi

  _bl_stamp=$(date +%Y%m%d-%H%M%S)
  cp -p "$CODEX_LIVE_AUTH" "$CODEX_LIVE_AUTH.$_bl_stamp.bak" || die "backup failed"
  harden_file "$CODEX_LIVE_AUTH.$_bl_stamp.bak"
}

# ---------------------------------------------------------------------------
# Shell integration
#
# Lives here rather than in install.sh so it works the same however the tools
# were installed. Homebrew formulae are forbidden from writing outside their own
# prefix, so `brew install` can only print a caveat - it can never edit a shell
# rc file. Putting the logic in codex-switch means brew users and from-source
# users run the identical command.
# ---------------------------------------------------------------------------

# Marker-delimited so the block can be removed again exactly, leaving whatever
# else the user keeps in the file untouched.
CODEX_RC_MARK_START="# >>> codex-accounts >>>"
CODEX_RC_MARK_END="# <<< codex-accounts <<<"

# The snippet ships next to bin/, in both layouts:
#   repo:  <repo>/bin/codex-switch      -> <repo>/shell/codex-accounts.sh
#   brew:  libexec/tools/codex-switch   -> libexec/shell/codex-accounts.sh
shell_snippet_path() {
  _ssp_root="$CODEX_ACCOUNTS_ROOT"

  # Under Homebrew, CODEX_ACCOUNTS_ROOT is the VERSIONED Cellar path. Writing
  # that into a shell rc file means the next `brew upgrade` moves it and the
  # source line breaks silently - no wrapper, no completions, no error anyone
  # notices. opt/ is the stable symlink Homebrew maintains for exactly this.
  case "$_ssp_root" in
    */Cellar/codex-accounts/*)
      _ssp_prefix=${_ssp_root%%/Cellar/*}
      if [ -d "$_ssp_prefix/opt/codex-accounts/libexec" ]; then
        _ssp_root="$_ssp_prefix/opt/codex-accounts/libexec"
      fi ;;
  esac

  printf '%s\n' "$_ssp_root/shell/codex-accounts.sh"
}

# Which rc file to edit, inferred from the login shell.
default_rcfile() {
  case "${SHELL##*/}" in
    zsh)  printf '%s\n' "${ZDOTDIR:-$HOME}/.zshrc" ;;
    bash) printf '%s\n' "$HOME/.bashrc" ;;
    *)    printf '%s\n' "$HOME/.profile" ;;
  esac
}

# Who owns a path. `stat` flags differ between BSD (-f %Su) and GNU (-c %U), so
# try both and fall back to ls. Only ever used to make an error message concrete,
# so an empty answer is survivable.
#
# ls is the last resort and runs on one known path; the filename never reaches
# the field being parsed.
# shellcheck disable=SC2012
path_owner() {
  stat -f '%Su' "$1" 2>/dev/null && return 0
  stat -c '%U' "$1" 2>/dev/null && return 0
  ls -ld "$1" 2>/dev/null | awk '{print $3; exit}'
}

rc_has_integration() {
  [ -f "$1" ] || return 1
  grep -qF "$CODEX_RC_MARK_START" "$1"
}

rc_add_integration() {
  _rai_rc="$1"
  _rai_snippet=$(shell_snippet_path)

  [ -f "$_rai_snippet" ] || die "cannot find the shell snippet at $_rai_snippet"

  if rc_has_integration "$_rai_rc"; then
    info "shell integration already present in $_rai_rc"
    return 0
  fi

  # Check writability before attempting the append. A bare failed redirect prints
  # the shell's own "Permission denied" and explains nothing about the cause -
  # which, in practice, is a dotfile left owned by root by a sudo'd installer.
  if [ -e "$_rai_rc" ]; then
    if [ ! -w "$_rai_rc" ]; then
      die "cannot write $_rai_rc - it is not writable by you
  owned by '$(path_owner "$_rai_rc")', you are '$(id -un)'
  a shell framework installed with sudo is the usual cause

  take ownership:
    sudo chown $(id -un) $_rai_rc

  or use a different file:
    codex-switch shell-init --rc ~/.zprofile

  or add this line yourself, wherever your shell reads it:
    source \"$_rai_snippet\""
    fi
  else
    _rai_dir=$(dirname "$_rai_rc")
    mkdir -p "$_rai_dir" || die "cannot create $_rai_dir"
    [ -w "$_rai_dir" ] || die "cannot create $_rai_rc - $_rai_dir is not writable
  owned by '$(path_owner "$_rai_dir")', you are '$(id -un)'
  add this line yourself instead, wherever your shell reads it:
    source \"$_rai_snippet\""
  fi

  {
    printf '\n%s\n' "$CODEX_RC_MARK_START"
    # Backticks are literal prose in the comment being written, not substitution.
    # shellcheck disable=SC2016
    printf '# Intercepts `codex login`/`logout` so they cannot overwrite a stored\n'
    printf '# account. Remove with: codex-switch shell-init --remove\n'
    printf 'source "%s"\n' "$_rai_snippet"
    printf '%s\n' "$CODEX_RC_MARK_END"
  } >> "$_rai_rc" || die "cannot write $_rai_rc"

  info "${C_GREEN}added${C_RESET} shell integration to $_rai_rc"
  info "${C_DIM}active in new shells; for this one:  source $_rai_rc${C_RESET}"
}

# rc_remove_integration <rc file> [only if it points at this snippet]
#
# The second argument matters when more than one install exists. Uninstalling a
# from-source copy used to strip the rc line even when a Homebrew copy still
# provided it, silently disarming the codex login guard.
rc_remove_integration() {
  _rri_rc="$1"
  _rri_only="${2:-}"
  if ! rc_has_integration "$_rri_rc"; then
    info "no shell integration in $_rri_rc"
    return 0
  fi

  if [ -n "$_rri_only" ] && ! grep -qF "$_rri_only" "$_rri_rc"; then
    info "left the shell integration in $_rri_rc alone"
    info "${C_DIM}it points at another install, not $_rri_only${C_RESET}"
    return 0
  fi

  [ -w "$_rri_rc" ] || die "cannot edit $_rri_rc - it is not writable by you
  owned by '$(path_owner "$_rri_rc")', you are '$(id -un)'
  take ownership with:  sudo chown $(id -un) $_rri_rc
  or delete the block between the codex-accounts markers by hand"

  # No `sed -i`: the flag differs between GNU and BSD. Rewrite via a temp file.
  #
  # Blank lines are buffered and emitted only once a non-blank line follows, which
  # drops the separator written before the block. Without that, an add/remove
  # cycle leaves a blank line behind and repeating it grows the file.
  _rri_tmp="$_rri_rc.codex-accounts.tmp"
  awk -v s="$CODEX_RC_MARK_START" -v e="$CODEX_RC_MARK_END" '
    $0 == s { skip = 1 }
    !skip {
      if ($0 == "") { blanks++ }
      else { while (blanks > 0) { print ""; blanks-- }; print }
    }
    $0 == e { skip = 0 }
  ' "$_rri_rc" > "$_rri_tmp" || die "cannot rewrite $_rri_rc"
  mv "$_rri_tmp" "$_rri_rc" || die "cannot replace $_rri_rc"

  info "${C_GREEN}removed${C_RESET} shell integration from $_rri_rc"
}

# ---------------------------------------------------------------------------
# Account metadata - the identity ground truth
#
# account_id is read FROM the credential, so it cannot detect that the credential
# itself was swapped. A bare `codex login` writes straight through the active
# symlink, replacing one account's stored credential with another account's, and
# nothing in the file disagrees with itself afterwards.
#
# So the account_id observed at save time is recorded separately, in account.json.
# A later mismatch is proof the credential was replaced by a different account's.
# ---------------------------------------------------------------------------

account_meta() { printf '%s\n' "$CODEX_ACCOUNTS_DIR/$1/account.json"; }

write_account_meta() {
  _wam_meta=$(account_meta "$1")
  _wam_id=$(auth_account_id "$(account_auth "$1")")
  [ -n "$_wam_id" ] || return 0          # API-key credentials have no identity
  printf '{\n  "account_id": "%s",\n  "recorded_at": "%s"\n}\n' \
    "$_wam_id" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$_wam_meta"
  harden_file "$_wam_meta"
}

meta_account_id() {
  _mai_meta=$(account_meta "$1")
  [ -f "$_mai_meta" ] || return 1
  _mai_id=$(auth_account_id_from_meta "$_mai_meta")
  [ -n "$_mai_id" ] || return 1
  printf '%s\n' "$_mai_id"
}

# account.json stores account_id at the top level, not nested under .tokens.
auth_account_id_from_meta() {
  case "$(_json_backend)" in
    jq)
      jq -r '(.account_id // "")' "$1" 2>/dev/null || true ;;
    python3)
      python3 -c '
import json,sys
try: d = json.load(open(sys.argv[1]))
except Exception: sys.exit(0)
print((d.get("account_id") or "") if isinstance(d, dict) else "")' "$1" 2>/dev/null || true ;;
    grep)
      grep -o '"account_id"[[:space:]]*:[[:space:]]*"[^"]*"' "$1" 2>/dev/null \
        | head -1 | sed 's/.*:[[:space:]]*"//; s/"$//' ;;
  esac
}

# Trust on first use: accounts saved before metadata existed get their current
# identity recorded, so drift is detected from here on. Documented in the README,
# because it does mean a store already contaminated is blessed as correct.
ensure_account_meta() {
  meta_account_id "$1" >/dev/null 2>&1 && return 0
  write_account_meta "$1"
}

# ---------------------------------------------------------------------------
# Preflight
#
# Two failure modes are detectable offline, and both used to surface as an
# HTTP 401 from deep inside Codex's MCP startup instead of as an error here.
# ---------------------------------------------------------------------------

# Does the stored credential still belong to the account it was saved as?
identity_drift() {
  _id_auth=$(account_auth "$1")
  [ -f "$_id_auth" ] || return 1
  _id_expected=$(meta_account_id "$1") || return 1
  _id_actual=$(auth_account_id "$_id_auth")
  [ -n "$_id_actual" ] || return 1
  [ "$_id_expected" = "$_id_actual" ] && return 1
  printf '%s\t%s\n' "$_id_expected" "$_id_actual"
}

# Any newer credential for the same account, anywhere we can see: the shared
# home, a backup, or another account directory. Its existence means a later login
# happened, which invalidated this copy server-side.
#
# Prints "<where>\t<its last_refresh>".
newer_credential_for_id() {
  _ncf_id="$1"
  _ncf_since="$2"
  # Captured before the `set --` below reuses the positional parameters as a
  # portable array of candidate files.
  _ncf_skip="${3:-}"
  [ -n "$_ncf_id" ] && [ -n "$_ncf_since" ] || return 1
  _ncf_best=""
  _ncf_at="$_ncf_since"

  # The shared home, but only as a real file - a symlink is an account file we
  # are already looking at directly.
  if [ -f "$CODEX_LIVE_AUTH" ] && [ ! -L "$CODEX_LIVE_AUTH" ]; then
    set -- "$CODEX_LIVE_AUTH"
  else
    set --
  fi
  for _ncf_bak in "$CODEX_LIVE_HOME"/auth.json.*.bak; do
    [ -f "$_ncf_bak" ] && set -- "$@" "$_ncf_bak"
  done
  for _ncf_other in $(list_accounts); do
    [ "$_ncf_other" = "$_ncf_skip" ] && continue
    _ncf_oauth=$(account_auth "$_ncf_other")
    [ -f "$_ncf_oauth" ] && set -- "$@" "$_ncf_oauth"
  done

  for _ncf_f in "$@"; do
    [ "$(auth_account_id "$_ncf_f")" = "$_ncf_id" ] || continue
    _ncf_f_at=$(auth_last_refresh "$_ncf_f")
    [ -n "$_ncf_f_at" ] || continue
    if [ "$_ncf_f_at" \> "$_ncf_at" ]; then
      _ncf_best="$_ncf_f"
      _ncf_at="$_ncf_f_at"
    fi
  done

  [ -n "$_ncf_best" ] || return 1
  printf '%s\t%s\n' "$_ncf_best" "$_ncf_at"
}

# Gate an account before Codex is launched with it. Prints an actionable error
# and returns 1 when the credential cannot be trusted.
#
# Offline only, by design: identity drift and supersession are both locally
# provable, and every launch paying for a network round-trip is not worth it.
# A token revoked with no local evidence still fails at runtime - `check --deep`
# is there for when that is the question.
preflight_account() {
  _pf_name="$1"
  ensure_account_meta "$_pf_name"

  if _pf_drift=$(identity_drift "$_pf_name"); then
    _pf_want=$(printf '%s' "$_pf_drift" | cut -f1)
    _pf_got=$(printf '%s' "$_pf_drift" | cut -f2)
    printf '%serror:%s '\''%s'\'' holds a different account than when it was saved\n' \
      "$C_RED" "$C_RESET" "$_pf_name" >&2
    printf '  expected %s\n  found    %s\n' "$_pf_want" "$_pf_got" >&2
    if _pf_owner=$(account_for_meta_id "$_pf_got"); then
      printf '  that credential belongs to '\''%s'\''\n' "$_pf_owner" >&2
    fi
    printf '  most likely a bare '\''codex login'\'' wrote through the active symlink\n' >&2
    printf '  fix:  codex-switch repair\n' >&2
    return 1
  fi

  _pf_auth=$(account_auth "$_pf_name")
  _pf_id=$(auth_account_id "$_pf_auth")
  _pf_at=$(auth_last_refresh "$_pf_auth")
  if [ -n "$_pf_id" ] && [ -n "$_pf_at" ] && \
     _pf_newer=$(newer_credential_for_id "$_pf_id" "$_pf_at" "$_pf_name"); then
    _pf_where=$(printf '%s' "$_pf_newer" | cut -f1)
    _pf_when=$(printf '%s' "$_pf_newer" | cut -f2)
    printf '%serror:%s '\''%s'\'' was invalidated by a later login\n' \
      "$C_RED" "$C_RESET" "$_pf_name" >&2
    printf '  its stored token predates a newer sign-in for the same account\n' >&2
    printf '  stored %s, newer %s\n  seen in %s\n' "$_pf_at" "$_pf_when" "$_pf_where" >&2
    printf '  fix:  codex-switch relogin %s\n' "$_pf_name" >&2
    return 1
  fi

  return 0
}

# Which account RECORDED this account_id as its identity.
account_for_meta_id() {
  [ -n "$1" ] || return 1
  for _afm_name in $(list_accounts); do
    if [ "$(meta_account_id "$_afm_name" 2>/dev/null)" = "$1" ]; then
      printf '%s\n' "$_afm_name"
      return 0
    fi
  done
  return 1
}

# Rescue a credential sitting in the shared home before it gets replaced.
#
# Any `codex login` leaves a REGULAR FILE at ~/.codex/auth.json. Relinking over
# it used to discard that credential silently - and because a fresh login
# invalidates the account's previous refresh token server-side, the stored copy
# it fell back to was already dead. That is the whole bug.
#
# So: identify the credential by account_id, file it under the account that owns
# it if it is newer than what is stored, and only then let the caller relink.
adopt_live_credential() {
  # A symlink means the live file already IS an account file; nothing to rescue.
  [ -e "$CODEX_LIVE_AUTH" ] || return 0
  [ -L "$CODEX_LIVE_AUTH" ] && return 0

  health_status "$CODEX_LIVE_AUTH" >/dev/null 2>&1 || return 0

  _alc_id=$(auth_account_id "$CODEX_LIVE_AUTH")
  if [ -z "$_alc_id" ]; then
    # API-key credentials have no identity to match on. backup_live_auth has
    # already preserved it, so there is nothing more to do safely.
    return 0
  fi

  if ! _alc_owner=$(account_for_id "$_alc_id"); then
    warn "the credential in $CODEX_LIVE_AUTH does not belong to any saved account
  it has been backed up, but nothing will refresh it from here on
  to keep it:  codex-switch save <name> --force   (before switching)"
    return 0
  fi

  _alc_stored=$(account_auth "$_alc_owner")
  _alc_live_at=$(auth_last_refresh "$CODEX_LIVE_AUTH")
  _alc_stored_at=$(auth_last_refresh "$_alc_stored")

  # Only adopt a strictly newer credential. Copying an older one over a newer
  # stored copy would recreate the bug in the opposite direction.
  if [ -n "$_alc_live_at" ] && [ -n "$_alc_stored_at" ] && \
     [ ! "$_alc_live_at" \> "$_alc_stored_at" ]; then
    return 0
  fi

  cp "$CODEX_LIVE_AUTH" "$_alc_stored.tmp" || die "cannot update $_alc_stored"
  mv "$_alc_stored.tmp" "$_alc_stored"
  harden_file "$_alc_stored"
  info "${C_GREEN}adopted${C_RESET} the newer credential in the shared home into '${C_BOLD}$_alc_owner${C_RESET}'"
}

# Each account directory doubles as a CODEX_HOME for codex-run, so it needs a
# config.toml. Symlink the shared one rather than copying, so editing the real
# config updates every account at once.
link_shared_config() {
  _lsc_dir="$1"
  [ -f "$CODEX_LIVE_CONFIG" ] || return 0          # nothing to share yet
  [ -e "$_lsc_dir/config.toml" ] && return 0       # real file or existing link: leave alone
  ln -s "$CODEX_LIVE_CONFIG" "$_lsc_dir/config.toml" 2>/dev/null || true
}
