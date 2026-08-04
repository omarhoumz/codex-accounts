# Design notes

Why this tool is shaped the way it is, and the measurements behind it.

## The problem

Codex keeps everything it knows locally in one home directory — `auth.json`,
`config.toml`, sessions, history, logs, MCP state — and assumes a single account
owns it. `codex logout && codex login` is the only supported way to change
accounts, which loses the previous credential entirely.

Two shapes of solution exist, and they solve different problems, so this ships
both:

- **Swap** the credential in the one home. Simple, plain `codex` keeps working,
  one account at a time.
- **Isolate** whole homes via `CODEX_HOME`. Concurrent, at the cost of split
  sessions and history.

## Measurements

Taken against Codex 0.146.0 (macOS, arm64) before any code was written. Each
one changed a decision.

| Question | Method | Result |
|---|---|---|
| Does `CODEX_HOME` really redirect all state? | `CODEX_HOME=/tmp/x codex login status` | Yes — state was created in the temp home only |
| Does Codex clobber a symlinked `auth.json`? | Symlinked `home/auth.json` → `store/auth.json`, ran `codex login --with-api-key` | **No** — it wrote *through* the link; the store file was updated and the symlink survived |
| What permissions does Codex use? | `ls -l` after login | `0644` — world-readable credentials |
| Is there a usable auth check? | `codex login status; echo $?` | Exit `0` signed in, `1` not |
| Does `--profile` help? | `codex --help` | No — it layers `$CODEX_HOME/<name>.config.toml`, config only, not auth |

## Decisions

### Symlink, not copy

The obvious swapper copies `auth.json` in and out of a store. It has a failure
mode that only shows up weeks later: Codex refreshes the OAuth token in place,
so the copy sitting in the store goes stale the moment the live token rotates.
Switch away and back, and you are restoring a token that was revoked.

Copying can be patched — save the live file back to its owning account before
every swap — but that only works if every swap goes through the tool, and it
still loses a refresh that happens after the last swap.

The symlink has no such window. Refreshes write through to the account file
continuously, because the account file *is* the live file. This depended on
Codex not replacing `auth.json` via temp-file-and-rename, which would break the
link — measured above, and it does not.

`codex-switch` re-establishes the link on every `use` regardless, so a future
Codex that does start replacing the file degrades to copy-like behaviour rather
than silently writing to a detached inode.

### Refresh-token rotation is the real hazard

Found the hard way on 2026-08-04, with two real accounts, after the first
version shipped. `codex-run work` failed with:

```
MCP client for `codex_apps` failed to start: HTTP 401
{ "code": "token_invalidated",
  "message": "Your authentication token has been invalidated. Please try signing in again." }
```

The five timestamped backups in `~/.codex/` turned out to be a timeline, and
they identified the cause without guesswork:

| snapshot | account | refresh token | issued |
|---|---|---|---|
| 12:38 | personal | `rt.1.AACkCiUd9` | 12:38 |
| 12:39 | work | `rt.1.AACiJwpNW` | 12:39 |
| 13:25 | personal | `rt.1.AAD7-N7zu` | 13:25 |
| 13:27 | work | `rt.1.AACI9_K3R` | 13:26 |
| `work/auth.json` | work | `rt.1.AACiJwpNW` | **12:39 — stale** |

The stored work credential was the *12:39* token, while a 13:26 login had already
replaced it. **OpenAI invalidates an account's previous refresh token when a new
login issues one**, so the stored copy was dead on arrival — and structurally
perfect, which is why the health check passed it.

The account ids were never confused (`7d49d1ed` personal, `37c74df1` work,
consistently). Two defects combined instead:

1. **`use` discarded a newer credential.** Any `codex login` leaves a regular file
   at `~/.codex/auth.json`. `use` replaced it with a symlink to the stored copy,
   throwing the fresh token away — it survived only because `backup_live_auth`
   happened to snapshot it first.
2. **The documented setup flow created that situation.** `codex logout && codex
   login && codex-switch save work` logs in through the shared home. Combined
   with (1), the store goes stale against the server and the tool then activates
   the dead credential.

Fixes, all covered by `test/credential-rotation.bats`:

- `adopt_live_credential` files a newer live credential under the account that
  owns it — matched by `account_id`, and only when strictly newer — before
  relinking. An unrecognised credential is backed up and reported, never dropped.
- `codex-switch login <name>` signs in with `CODEX_HOME` set to the account
  directory. The `logout && login` flow is gone from every doc.
- `warn_if_superseded` scans backups for a newer credential for the same account
  and warns, since that is the only local evidence a stored copy is dead.
- `save`, `login` and `codex-run --init` refuse or warn when one `account_id`
  would occupy two directories — both copies would rotate each other to death.

### The bare `codex login` hole, and why detection is not enough

Fixing the above left one entry point uncovered, found by walking through a
plain-terminal sequence: `codex login` → `codex-run personal` → `codex-run work`.

Measured, with a fake API key and scratch directories:

```
store/work/auth.json before:  {"OPENAI_API_KEY":"sk-WORK-original"}
CODEX_HOME=home codex login --with-api-key   # home/auth.json -> store/work/auth.json
store/work/auth.json after:   {"OPENAI_API_KEY":"sk-PERSONAL-newlogin"}
symlink: intact
```

The write-through that makes the symlink correct for *refreshes* makes it wrong
for *logins*. Signing in as one account overwrites whichever account is active,
and the login simultaneously invalidates the signed-in account's own stored copy.
Both accounts break, with no output. This is the likeliest origin of the original
report.

Adoption cannot help here: it triggers only when the live file is a regular file,
and through a symlink there is nothing left to adopt — the store is already
overwritten.

Two mechanisms, because they cover different shells:

- **Prevention — `shell/codex-accounts.sh`.** A `codex` shell function that
  redirects `login`/`logout` to `codex-switch` and passes everything else through.
  `codex login status` stays allowed, being read-only. This is the only layer that
  stops the damage rather than reporting it. Opt-in, since it defines a shell
  function and belongs in a file the user controls.
- **Detection — `account.json` + preflight.** The wrapper is absent in scripts,
  cron, and any shell that has not sourced it. So each account records the
  `account_id` it was saved with; `preflight_account` compares it before Codex is
  launched and refuses on a mismatch, or on any newer credential for the same
  account. `codex-switch repair` re-files a misplaced credential to its owner.

Recording identity separately is the load-bearing part. `account_id` read from
the credential is self-consistent no matter which account wrote it, so there is
nothing to compare against without an external record.

Preflight is deliberately offline. Both detectable modes are locally provable,
and charging every launch a network round-trip to catch a third mode — silent
server-side revocation — is a bad trade; `check --deep` covers that on demand.

Trust-on-first-use for stores predating `account.json` is a knowing compromise: it
blesses an already-contaminated store as correct. The alternative, refusing to run
until every account is re-verified, punishes the common case to catch the rare one.
Called out in the README instead.

**What would have prevented it:** the first version tested credential *files*
thoroughly and the credential *lifecycle* not at all. The measurement table below
established that a symlink survives a write, but never asked what makes a
well-formed token stop working. A regression test needs an identity and an age on
its fixtures, not just a valid shape — which is why `fixture_chatgpt_id` takes
`account_id` and `last_refresh`.

A second bug fell out of the fix: `jq` exits 5 on a parse error, so a plain
`id=$(auth_account_id "$f")` assignment under `set -e` killed the script silently
before `die` could report anything. Every JSON reader now ends `|| true` — a
missing field is a value, not a failure.

### Health check accepts two credential shapes

The intuitive check — does `auth.json` contain `"access_token"` — is wrong. An
API-key account looks like this, with no token field at all:

```json
{ "auth_mode": "apikey", "OPENAI_API_KEY": "sk-..." }
```

A ChatGPT account nests the token under `tokens.access_token`. Checking for only
one shape rejects a perfectly valid account as corrupt. So:

1. present and non-empty
2. parses as JSON
3. carries **either** `tokens.access_token` **or** `OPENAI_API_KEY`

Tiers 1–3 are offline and instant. `--deep` adds `codex login status`, which is
the only check that can tell a well-formed credential from a live one; it needs
the network, so it is opt-in.

JWT expiry parsing was considered and dropped. It duplicates what `--deep`
already answers authoritatively, and needs base64url decoding that differs
between GNU and BSD `base64`.

### Shared config, isolated state

Every account directory doubles as a `CODEX_HOME`, so it needs a `config.toml`.
Giving each a real copy means editing N files and watching them drift. Instead
each account symlinks the shared `~/.codex/config.toml`, and `link_shared_config`
skips any account that already has a real file — so a per-account override is
just "delete the symlink, write a file".

### The marker file is not trusted

Two things could say which account is active: the `.current` marker, and where
`~/.codex/auth.json` actually points. They disagree after `codex logout && codex
login`, which replaces the symlink with a fresh regular file while the marker
still names the old account.

`linked_account()` reports only what the filesystem says, and anything that must
not act on a stale belief uses it. `current_account()` may fall back to the
marker for display. Conflating the two was a real bug: the "don't save the
active account under a second name" guard used the marker and so blocked
legitimate saves of a genuinely new credential. Caught by the test suite.

### bash 3.2

macOS still ships bash 3.2 from 2007. Targeting it rules out associative
arrays, `${var,,}`, and `readlink -f`. CI runs on macOS as well as Linux
specifically to keep this honest, and reports the runner's bash version so an
image change is visible rather than silent.

## What was deliberately left out

- **Automatic account rotation on rate limit.** Requires reading Codex internals
  that are not a stable interface.
- **Encrypting the store / Keychain integration.** `0600` in `$HOME` matches
  what Codex, `gh`, `aws` and `npm` already do; encryption implies a passphrase
  prompt on every switch, which would be worse than the risk it addresses.
- **Copy-based swapping as an option.** Two code paths, one of which is known to
  lose tokens.
- **A daemon or shell hook to display the active account.** A `precmd` snippet in
  the README covers it without a background process.

## Testing

- `bats test/` — 64 tests against a scratch `HOME`, covering both credential
  shapes, every error path, and the install/uninstall roundtrip. No test can
  touch a real credential.
- `test/clean-env.sh` — Docker container with no `jq`, no `python3`, no `codex`
  and no `~/.local/bin`, exercising the true end-user path including the grep
  fallback JSON reader.
- CI — the suite on macOS and Linux, plus a run with `jq` and `python3` removed,
  plus an install/uninstall roundtrip that deliberately does not install Codex.
- `documentation/manual-smoke-test.md` — the handful of things needing two real
  accounts and a browser, which no automated test can cover.
