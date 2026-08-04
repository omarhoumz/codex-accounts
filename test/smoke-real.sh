#!/usr/bin/env bash
#
# Smoke steps 3, 5, 6 and 7 from documentation/manual-smoke-test.md, against
# REAL accounts. Deliberately not part of CI: it spends a few API calls and
# touches the live Codex home.
#
#   ./test/smoke-real.sh
#
# Expects two saved accounts, personal and work, both signed in.
#
# Two safety rules, both learned the hard way:
#
#   - ABORTS if any codex process is already running. The switch interlock would
#     refuse every step, and the failures would look like tool bugs.
#   - Kills only pids it started itself. Never `pkill -x codex` - that kills the
#     user's own interactive sessions.
#
# Step 4 (a real token refresh writing through the symlink) is not automated: it
# needs hours of ordinary use for a token to rotate. Do that one by hand.

set -u

export PATH="$HOME/.local/bin:$PATH"
export NO_COLOR=1

pass=0
fail=0

ok()  { printf '  PASS  %s\n' "$1"; pass=$((pass + 1)); }
bad() { printf '  FAIL  %s\n' "$1"; fail=$((fail + 1)); }

# verdict <rc> <pass message> <fail message>
verdict() {
  if [ "$1" -eq 0 ]; then ok "$2"; else bad "$3"; fi
}

acct() {
  python3 -c "import json,sys;print((json.load(open(sys.argv[1])).get('tokens') or {}).get('account_id',''))" \
    "$1" 2>/dev/null
}

if pgrep -x codex >/dev/null 2>&1; then
  printf 'ABORT: codex is already running (pid %s)\n' "$(pgrep -x codex | tr '\n' ' ')"
  printf '  the switch interlock will refuse every step - quit it and re-run\n'
  exit 2
fi

for a in personal work; do
  if [ ! -f "$HOME/.codex-accounts/$a/auth.json" ]; then
    printf 'ABORT: no saved account %s - this script expects personal and work\n' "$a"
    exit 2
  fi
done

start_active=$(codex-switch which 2>/dev/null || echo "")
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

count_sessions() {
  find "$HOME/.codex-accounts/$1/sessions" -type f 2>/dev/null | wc -l | tr -d ' '
}

# ---------------------------------------------------------------------------
echo "=== 3. switching changes identity ==="
# `codex login status` prints only "Logged in using ChatGPT" for an OAuth
# account, so it cannot distinguish them. Compare account_id instead.
codex-switch use personal >/dev/null 2>&1
live_p=$(acct "$HOME/.codex/auth.json")
link_p=$(readlink "$HOME/.codex/auth.json")
codex-switch use work >/dev/null 2>&1
live_w=$(acct "$HOME/.codex/auth.json")
link_w=$(readlink "$HOME/.codex/auth.json")

if [ -n "$live_p" ] && [ -n "$live_w" ] && [ "$live_p" != "$live_w" ]; then v=0; else v=1; fi
verdict "$v" "identity follows the switch ($live_p -> $live_w)" \
           "identity did not change: '$live_p' vs '$live_w'"

case "$link_p" in
  *personal/auth.json) ok "symlink followed 'use personal'" ;;
  *) bad "after 'use personal' the link was $link_p" ;;
esac
case "$link_w" in
  *work/auth.json) ok "symlink followed 'use work'" ;;
  *) bad "after 'use work' the link was $link_w" ;;
esac

if codex login status >/dev/null 2>&1; then v=0; else v=1; fi
verdict "$v" "codex accepts the active credential" "codex rejects the active credential"

# ---------------------------------------------------------------------------
echo
echo "=== 5. concurrency ==="
before_p=$(count_sessions personal)
before_w=$(count_sessions work)

( cd /tmp && codex-run personal exec --skip-git-repo-check "reply with exactly: P" \
    </dev/null >"$tmp/p.txt" 2>&1 ) &
job_p=$!
( cd /tmp && codex-run work exec --skip-git-repo-check "reply with exactly: W" \
    </dev/null >"$tmp/w.txt" 2>&1 ) &
job_w=$!
wait "$job_p"; rc_p=$?
wait "$job_w"; rc_w=$?

if [ "$rc_p" -eq 0 ] && [ "$rc_w" -eq 0 ]; then v=0; else v=1; fi
verdict "$v" "both accounts ran at the same time" \
           "concurrent run failed (personal=$rc_p work=$rc_w)"

if grep -qi "token_invalidated" "$tmp/p.txt" "$tmp/w.txt"; then
  bad "a token was invalidated during concurrent use"
else
  ok "no token_invalidated during concurrent use"
fi

if grep -qi "MCP startup incomplete" "$tmp/p.txt" "$tmp/w.txt"; then
  bad "MCP startup failed"
else
  ok "MCP startup clean in both"
fi

after_p=$(count_sessions personal)
after_w=$(count_sessions work)
if [ "$after_p" -gt "$before_p" ] && [ "$after_w" -gt "$before_w" ]; then v=0; else v=1; fi
verdict "$v" "each account recorded its own session (personal $before_p->$after_p, work $before_w->$after_w)" \
           "session history not separated (personal $before_p->$after_p, work $before_w->$after_w)"

if [ "$(codex-switch which)" = "work" ]; then v=0; else v=1; fi
verdict "$v" "active account unchanged by codex-run" "codex-run changed the active account"

# ---------------------------------------------------------------------------
echo
echo "=== 6. running-Codex interlock ==="
pids_before=$(pgrep -x codex 2>/dev/null | sort)
# mcp-server exits at once if stdin is closed, so hold it open.
sleep 120 | codex mcp-server >/dev/null 2>&1 &
holder=$!
sleep 3
pids_after=$(pgrep -x codex 2>/dev/null | sort)
ours=$(comm -13 <(printf '%s\n' "$pids_before") <(printf '%s\n' "$pids_after"))

if [ -n "$ours" ]; then
  ok "a codex process is detectable"

  out=$(codex-switch use personal 2>&1)
  rc=$?
  if [ "$rc" -ne 0 ]; then v=0; else v=1; fi
  verdict "$v" "refused to switch while codex is running" "switched anyway (rc=$rc)"

  case "$out" in
    *"currently running"*) ok "the refusal explains why" ;;
    *) bad "unclear refusal: $out" ;;
  esac

  printed=1
  for pid in $ours; do
    case "$out" in *"$pid"*) ;; *) printed=0 ;; esac
  done
  if [ "$printed" -eq 1 ]; then v=0; else v=1; fi
  verdict "$v" "the refusal names the blocking pid" "the refusal did not name the pid"

  if [ "$(codex-switch which)" = "work" ]; then v=0; else v=1; fi
  verdict "$v" "the active account was not changed" "active account changed despite refusal"

  codex-switch use personal --force >/dev/null 2>&1
  if [ "$(codex-switch which)" = "personal" ]; then v=0; else v=1; fi
  verdict "$v" "--force overrides the interlock" "--force did not override"
else
  bad "could not start a codex process to test against"
fi

# Only what we started.
kill "$holder" 2>/dev/null
wait "$holder" 2>/dev/null
for pid in $ours; do
  kill "$pid" 2>/dev/null
done
sleep 1
leaked=""
for pid in $ours; do
  if kill -0 "$pid" 2>/dev/null; then leaked="$leaked $pid"; fi
done
if [ -z "$leaked" ]; then v=0; else v=1; fi
verdict "$v" "cleaned up only what this test started" "leaked:$leaked"

# ---------------------------------------------------------------------------
echo
echo "=== 7. restore ==="
codex-switch restore >/dev/null 2>&1

if [ -f "$HOME/.codex/auth.json" ] && [ ! -L "$HOME/.codex/auth.json" ]; then v=0; else v=1; fi
verdict "$v" "the live auth.json is a regular file again" "it is still a symlink, or missing"

if cmp -s "$HOME/.codex/auth.json" "$HOME/.codex/auth.json.bak"; then v=0; else v=1; fi
verdict "$v" "it matches the backup" "it does not match the backup"

if [ -f "$HOME/.codex-accounts/personal/auth.json" ] && [ -f "$HOME/.codex-accounts/work/auth.json" ]; then v=0; else v=1; fi
verdict "$v" "both saved accounts survived restore" "an account was lost"

# Not pass/fail: a backup older than the account's last login is invalid by
# rotation, which is expected rather than broken.
if codex login status >/dev/null 2>&1; then
  printf '  NOTE  the restored credential still authenticates\n'
else
  printf '  NOTE  the restored credential is rejected - expected when the backup\n'
  printf '        predates a later login, since rotation invalidated it\n'
fi

# ---------------------------------------------------------------------------
echo
echo "=== putting things back ==="
target="$start_active"
case "$target" in
  ""|*" "*) target="work" ;;   # 'which' prints prose when nothing is active
esac
codex-switch use "$target" >/dev/null 2>&1
if [ "$(codex-switch which)" = "$target" ]; then v=0; else v=1; fi
verdict "$v" "active account restored to '$target'" "could not restore the active account"

if codex login status >/dev/null 2>&1; then v=0; else v=1; fi
verdict "$v" "active credential works" "active credential broken"

echo
printf 'PASS %d   FAIL %d\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
