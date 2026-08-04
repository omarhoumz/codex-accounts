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
