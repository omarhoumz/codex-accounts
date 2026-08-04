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

CODEX_ACCOUNTS_VERSION="0.1.0"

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
    printf "no accounts saved yet - run 'codex-switch save <name>'\n" >&2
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

# The newest timestamped backup holding a credential for this account_id, if it
# is newer than `since`. Prints "<path>\t<last_refresh>".
#
# This is what detects the situation that caused the original bug: a later login
# for an account happened somewhere else, so the stored copy is already dead
# server-side even though it is structurally perfect.
newest_backup_for_id() {
  _nbi_id="$1"
  _nbi_since="$2"
  [ -n "$_nbi_id" ] || return 1
  _nbi_best=""
  _nbi_best_at="$_nbi_since"

  for _nbi_bak in "$CODEX_LIVE_HOME"/auth.json.*.bak; do
    [ -f "$_nbi_bak" ] || continue
    [ "$(auth_account_id "$_nbi_bak")" = "$_nbi_id" ] || continue
    _nbi_at=$(auth_last_refresh "$_nbi_bak")
    [ -n "$_nbi_at" ] || continue
    # ISO-8601 sorts lexically, so > is a real time comparison here.
    case "$_nbi_at" in
      "$_nbi_best_at") continue ;;
    esac
    if [ "$_nbi_at" \> "$_nbi_best_at" ]; then
      _nbi_best="$_nbi_bak"
      _nbi_best_at="$_nbi_at"
    fi
  done

  [ -n "$_nbi_best" ] || return 1
  printf '%s\t%s\n' "$_nbi_best" "$_nbi_best_at"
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

# Warn when the credential we are about to activate has been superseded.
#
# A later login for the same account, made anywhere else, invalidates this one
# server-side. Structural health checks cannot see that; a newer copy sitting in
# a backup is the local evidence that it happened.
warn_if_superseded() {
  _wis_auth=$(account_auth "$1")
  [ -f "$_wis_auth" ] || return 0

  _wis_id=$(auth_account_id "$_wis_auth")
  [ -n "$_wis_id" ] || return 0
  _wis_at=$(auth_last_refresh "$_wis_auth")
  [ -n "$_wis_at" ] || return 0

  _wis_found=$(newest_backup_for_id "$_wis_id" "$_wis_at") || return 0
  _wis_path=$(printf '%s' "$_wis_found" | cut -f1)
  _wis_newer=$(printf '%s' "$_wis_found" | cut -f2)

  warn "'$1' may already be invalid - a newer credential for the same account exists
  stored:     $_wis_at
  superseded by: $_wis_newer
  found in:   $_wis_path
  a later login invalidates the earlier token server-side, so this one is
  probably dead. verify with:  codex-switch check $1 --deep
  if it fails, sign in again:   codex-switch login $1 --force"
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
