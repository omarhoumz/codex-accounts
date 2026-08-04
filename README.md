# codex-accounts

Manage multiple OpenAI Codex CLI accounts on one machine.

The `codex` CLI keeps its state — credentials, sessions, history, logs — in a
single home directory and assumes one account lives there. Two tools, two ways
around that:

| | | |
|---|---|---|
| **`codex-switch`** | one account at a time, in the normal `~/.codex` | `codex-switch use work` |
| **`codex-run`** | several accounts at once, each isolated | `codex-run work` |

Both read the same account store, so an account saved once works with either.

## Install

```sh
brew install omarhoumz/tap/codex-accounts
```

Or from source:

```sh
git clone https://github.com/omarhoumz/codex-accounts.git
cd codex-accounts
./install.sh              # links into ~/.local/bin
```

`./install.sh --uninstall` removes the links again. It never touches
`~/.codex-accounts`, so saved accounts survive an uninstall.

Requires `bash` and the [Codex CLI](https://github.com/openai/codex). `jq` is
used when present but is not required.

## Setup

Sign in to each account, one command each:

```sh
codex-switch login personal
codex-switch login work        # sign out of ChatGPT in your browser first
codex-switch use personal
```

`login` signs in with `CODEX_HOME` pointed at the account's own directory, so
each credential is written where it will live.

> **Do not use `codex logout && codex login` to add an account.** A login in the
> shared `~/.codex` invalidates the stored copy of whichever account it replaces —
> see [Rotation](#rotation-the-thing-that-bites) below. `codex-switch login` exists
> to avoid it.

Signing out of ChatGPT in the browser between logins matters: otherwise the
second login silently re-authorizes the *same* account into a second directory,
and the two copies then invalidate each other. `codex-switch login` detects this
and warns, but the browser step avoids it entirely.

`codex-switch list` shows what you have:

```
  ACCOUNT          MODE      HEALTH
* personal         chatgpt   ok
  work             apikey    ok
```

Your original `~/.codex/auth.json` is backed up to `~/.codex/auth.json.bak` the
first time, plus a timestamped copy on every save. `codex-switch restore` puts
it back and leaves the store alone.

## Switching — `codex-switch`

```sh
codex-switch login work      # sign in to a new account, in its own home
codex-switch use work        # make 'work' the active account
codex-switch which           # -> work
codex-switch list            # all accounts, with health
codex-switch check work      # validate the stored credential
codex-switch check work --deep   # ask Codex itself whether it still works
codex-switch rm old-account
codex-switch restore         # undo: put the original auth.json back
```

After a switch, plain `codex` runs as that account. Nothing else changes.

## Running side by side — `codex-run`

```sh
# terminal 1
codex-run personal

# terminal 2
codex-run work
```

Each gets its own `CODEX_HOME`, so credentials, sessions, history and logs stay
separate and the two never collide. Arguments pass straight through:

```sh
codex-run work exec "fix the failing test"
codex-run personal --model gpt-5
```

To set up an account that has never been signed in:

```sh
codex-run --init work
```

`config.toml` is deliberately *not* isolated — every account symlinks the shared
`~/.codex/config.toml`, so settings live in one place. To give one account its
own settings, replace that symlink with a real file:

```sh
rm ~/.codex-accounts/work/config.toml
$EDITOR ~/.codex-accounts/work/config.toml
```

## Aliases

```sh
alias cs='codex-switch'
alias csl='codex-switch list'
alias codex-personal='codex-run personal'
alias codex-work='codex-run work'
```

To keep the active account visible in your prompt:

```sh
# zsh
precmd() { CODEX_ACCT=$(codex-switch which 2>/dev/null) }
RPROMPT='%F{242}${CODEX_ACCT:+codex:$CODEX_ACCT}%f'
```

## Which one should I use?

Use **`codex-switch`** when you work as one account at a time and want plain
`codex` to keep working. Use **`codex-run`** when you want two accounts open at
once, or want each account's session history kept apart.

They compose: switch your default, and use `codex-run` for one-off work as
another account without disturbing it.

## How it works

`codex-switch` makes `~/.codex/auth.json` a **symlink** into
`~/.codex-accounts/<name>/auth.json` rather than copying the file. This matters:
Codex refreshes the OAuth token in place, and a copy-based swapper leaves the
saved copy holding a token that has since been rotated away — so switching back
weeks later lands you on a dead credential. Through a symlink, the refresh
writes into the account's own file. Verified against Codex 0.146.0.

`codex-run` sets `CODEX_HOME`, which Codex honours for its entire state
directory.

### Rotation, the thing that bites

OpenAI rotates an account's refresh token on every login: a new sign-in
**invalidates the previous one server-side**. So any stored copy older than the
account's most recent login is already dead, no matter how well-formed it looks.
It fails as an HTTP 401 `token_invalidated`, usually surfacing first as
`MCP client for codex_apps failed to start` — because the connector scopes in the
OAuth grant are the first thing to authenticate when Codex starts.

Three consequences, all handled:

- **A login in the shared home strands the stored copy.** So `codex-switch use`
  adopts a newer credential found at `~/.codex/auth.json` back into the account
  that owns it — matched by `account_id` — before relinking. It never discards it.
- **One account must not live in two directories.** Both copies rotate against
  each other until both die. `save`, `login` and `codex-run --init` all refuse or
  warn on a duplicate `account_id`.
- **A superseded credential cannot be detected structurally.** When a backup
  holds a newer credential for the account you are switching to, `use` warns and
  points at it. Otherwise only `check --deep` — or a real request — can tell.

This is also why `codex-switch` binds by symlink: a refresh writes through to the
account file, so the stored copy stays current instead of decaying into exactly
this failure.

**Health checks** accept either shape of credential. An API-key account's
`auth.json` is `{"auth_mode":"apikey","OPENAI_API_KEY":"sk-..."}` — no
`access_token` field anywhere — so checking for one would reject a perfectly
good account. The check requires valid JSON plus *either* `tokens.access_token`
*or* `OPENAI_API_KEY`; `--deep` adds `codex login status`, the only check that
proves a credential is still live.

**Permissions.** Codex writes `auth.json` world-readable (`0644`). These tools
re-tighten it to `0600` on every write, and keep the store at `0700`.

Design notes and the measurements behind these choices are in
[`documentation/design.md`](documentation/design.md).

## Safety

- Never switches while `codex` is running — it would rewrite `auth.json` on
  exit and undo the switch. `--force` overrides.
- Never overwrites a saved account without `--force`.
- Never saves the active account under a second name by accident.
- Never discards a credential: a newer one in the shared home is adopted into
  its owning account, and anything unrecognised is backed up and reported.
- Never lets one ChatGPT account occupy two directories, which would make both
  copies invalid.
- Account names are restricted to `[A-Za-z0-9_-]`, so they cannot escape the
  store.
- Refuses to switch to a credential that fails its health check.

Your credentials live in `~/.codex-accounts/`, never in this repository.

## Development

```sh
bats test/            # 75 tests
shellcheck -x -P bin:. bin/codex-switch bin/codex-run install.sh lib/common.sh
./test/clean-env.sh   # end-user simulation in a Docker container
```

Targets bash 3.2, the version macOS still ships. No associative arrays, no
`${var,,}`, no `readlink -f`. CI runs the suite on macOS and Linux, and once
more with `jq` and `python3` removed to exercise the fallback JSON reader.

## License

MIT
