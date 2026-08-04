#!/usr/bin/env bash
#
# End-user simulation in a clean Linux container.
#
# The bats suite runs on a developer machine, where ~/.local/bin already exists,
# jq is installed and PATH is already right. This script proves the tools work
# where none of that is true: a bare container with no jq, no codex, and a
# freshly created HOME.
#
# Requires Docker. Not part of CI - CI covers the same ground on its own
# runners; this is for checking a real end-user path locally before a release.
#
#   ./test/clean-env.sh            # default image
#   ./test/clean-env.sh alpine     # a musl/busybox image, for portability

set -euo pipefail

IMAGE="${1:-debian:stable-slim}"
REPO="$(cd "$(dirname "$0")/.." && pwd -P)"

printf '\n=== clean-env test: %s ===\n\n' "$IMAGE"

docker run --rm -i \
  -v "$REPO:/src:ro" \
  -e HOME=/home/tester \
  "$IMAGE" sh -s <<'SCRIPT'
set -eu

# A brand new user home: no ~/.local/bin, no ~/.codex, nothing.
mkdir -p /home/tester
cd /home/tester

# Copy out of the read-only mount so the install symlinks have a writable target.
cp -r /src /home/tester/codex-accounts
cd /home/tester/codex-accounts

echo "--- environment ---"
echo "bash:    $(command -v bash || echo 'ABSENT')"
echo "jq:      $(command -v jq || echo 'absent (expected - exercises the fallback)')"
echo "python3: $(command -v python3 || echo 'absent')"
echo "codex:   $(command -v codex || echo 'absent (expected)')"

echo
echo "--- install into a home that has no ~/.local/bin ---"
./install.sh
test -L /home/tester/.local/bin/codex-switch || { echo "FAIL: not installed"; exit 1; }

export PATH="/home/tester/.local/bin:$PATH"

echo
echo "--- tools run without codex present ---"
codex-switch --version
codex-switch list

echo
echo "--- save and switch two accounts ---"
mkdir -p /home/tester/.codex
cat > /home/tester/.codex/auth.json <<'JSON'
{"auth_mode":"chatgpt","tokens":{"access_token":"fake-token-one"}}
JSON
codex-switch save personal

rm /home/tester/.codex/auth.json
cat > /home/tester/.codex/auth.json <<'JSON'
{"auth_mode":"apikey","OPENAI_API_KEY":"sk-fake-two"}
JSON
codex-switch save work

codex-switch list
test "$(codex-switch which)" = "work" || { echo "FAIL: wrong active account"; exit 1; }

codex-switch use personal
test "$(codex-switch which)" = "personal" || { echo "FAIL: switch did not take"; exit 1; }

echo
echo "--- refresh writes through the symlink ---"
cat > /home/tester/.codex/auth.json <<'JSON'
{"auth_mode":"chatgpt","tokens":{"access_token":"rotated-in-container"}}
JSON
grep -q rotated-in-container /home/tester/.codex-accounts/personal/auth.json \
  || { echo "FAIL: refresh did not reach the account file"; exit 1; }
echo "ok: rotated token landed in the account file"

echo
echo "--- credentials are not world-readable ---"
perms=$(ls -l /home/tester/.codex-accounts/personal/auth.json | cut -c1-10)
test "$perms" = "-rw-------" || { echo "FAIL: perms are $perms"; exit 1; }
echo "ok: $perms"

echo
echo "--- codex-run fails clearly when codex is absent ---"
if codex-run personal 2>/dev/null; then
  echo "FAIL: should have refused"; exit 1
fi
codex-run personal 2>&1 | grep -q "not installed" || { echo "FAIL: unclear error"; exit 1; }
echo "ok: clear error, no stack trace"

echo
echo "--- uninstall leaves nothing behind but keeps accounts ---"
./install.sh --uninstall
test ! -e /home/tester/.local/bin/codex-switch || { echo "FAIL: link remains"; exit 1; }
test ! -e /home/tester/.local/bin/codex-run || { echo "FAIL: link remains"; exit 1; }
test -f /home/tester/.codex-accounts/personal/auth.json || { echo "FAIL: accounts destroyed"; exit 1; }
echo "ok: links gone, accounts intact"

echo
echo "=== ALL CLEAN-ENV CHECKS PASSED ==="
SCRIPT
