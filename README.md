> [!WARNING]
> **Archived.** Use [`agentic`](https://github.com/omarhoumz/agentic) instead —
> multi-provider account manager for Codex **and** Cursor Agent CLI.
>
> Migrate: `brew install omarhoumz/tap/agentic && agentic migrate`
>
> Mapping: `codex-switch use work` → `agentic use codex work`,
> `codex-run work …` → `agentic run codex work -- …`,
> `codex-accounts login work` → `agentic login codex work`.

# codex-accounts

Manage multiple OpenAI Codex CLI accounts on one machine.

**[omarhoumz.github.io/codex-accounts](https://omarhoumz.github.io/codex-accounts/)** —
what it is and how to start, in one page. This file is the reference.

The `codex` CLI keeps its state — credentials, sessions, history, logs — in a
single home directory and assumes one account lives there. Two tools, two ways
around that:

| | | |
|---|---|---|
| **`codex-accounts`** | one entry point for every command | `codex-accounts --help` |
| **`codex-switch`** | one account at a time, in the normal `~/.codex` | `codex-switch use work` |
| **`codex-run`** | several accounts at once, each isolated | `codex-run work` |

`codex-accounts <verb>` does everything; `codex-switch` and `codex-run` are
shorthands for the two verbs used most, taking identical arguments. All three
read the same account store, so an account saved once works with any of them.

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

### Shell integration — optional, recommended

One command, however you installed:

```sh
codex-switch shell-init            # add it
codex-switch shell-init --remove   # take it out again
```

It appends a marked block to `~/.zshrc` (or `~/.bashrc`, or `$ZDOTDIR/.zshrc` —
`--rc FILE` overrides), is idempotent, and removes cleanly without touching
anything else in the file. Takes effect in new shells.

`brew install` does **not** do this for you, and cannot: Homebrew forbids formulae
from writing outside their own prefix, so it prints a caveat pointing at the
command instead. From source, `./install.sh --shell-init` runs the same code — one
implementation, two entry points.

To add the line by hand instead:

```sh
source "$(codex-switch shell-init --print)"
```

If it reports your rc file is not writable, the file is owned by another user —
usually because a shell framework was installed with `sudo`:

```sh
ls -l ~/.zshrc                  # owner is root, not you
sudo chown "$(id -un)" ~/.zshrc
```

Or point it at a file you do own, e.g. `codex-switch shell-init --rc ~/.zprofile`.

**What it does.** Defines a `codex` shell function that intercepts exactly two
subcommands:

| you type | with integration | without |
|---|---|---|
| `codex login` | refused, pointing at `codex-switch login` / `relogin` | runs — and can overwrite a stored account |
| `codex logout` | refused, pointing at `codex-switch relogin` / `restore` | runs — clears the active account's credential |
| `codex login status` | passes through | passes through |
| `codex exec`, `codex resume`, everything else | passes through | passes through |

Nothing else changes. With no account store present the wrapper does nothing at
all, so a machine that does not use the manager behaves exactly like plain Codex.
To override it deliberately: `command codex login`.

**It is genuinely optional.** Everything works without it. The two layers differ
only in *when* they act:

- **Without it — detection.** A bare `codex login` still overwrites the active
  account's stored credential. The tools notice before Codex is ever launched and
  refuse with the fix (`codex-switch repair` / `relogin`). Recoverable, but you
  have lost a credential and must sign in again.
- **With it — prevention.** The login never happens, so nothing is overwritten
  and nothing needs repairing.

**Consequences of skipping it**, concretely: one mistyped `codex login` while an
account is active breaks two accounts at once — the active one gets the wrong
credential written into it, and the account you signed in as has its stored token
invalidated server-side. Both need `codex-switch relogin`, which means two browser
sign-ins. The mechanism is [A bare `codex login` is the
trap](#a-bare-codex-login-is-the-trap).

**Consequences of using it:** `codex login` and `codex logout` stop working as
muscle memory in configured shells, and you get a message telling you what to run
instead. If you script around `codex login`, use `command codex login` to bypass
the function.

The wrapper only exists in shells that sourced it — scripts, cron jobs and fresh
terminals are still covered by detection alone. That is why both layers exist.

## Setup

The whole thing, from nothing:

```sh
brew install codex                              # if you do not have it yet
brew install omarhoumz/tap/codex-accounts
codex-switch login personal                     # browser sign-in
codex-switch login work                         # sign out of ChatGPT in the browser first
codex-switch use personal
```

That is it. `login` signs in with `CODEX_HOME` pointed at the account's own
directory, so each credential is written where it will live — you never run
`codex login` yourself, and never move files by hand.

> **Do not use `codex logout && codex login` to add an account.** A login in the
> shared `~/.codex` invalidates the stored copy of whichever account it replaces —
> see [Rotation](#rotation-the-thing-that-bites) below. `codex-switch login` exists
> to avoid it, and the optional [shell
> integration](#shell-integration--optional-recommended) stops you doing it by
> accident.

Signing out of ChatGPT in the browser between logins matters: otherwise the
second login silently re-authorizes the *same* account into a second directory,
and the two copies then invalidate each other. `codex-switch login` detects this
and warns, but the browser step avoids it entirely.

`codex-switch list` shows what you have:

```
  ACCOUNT          MODE      HEALTH
* personal         chatgpt   ok
  work             chatgpt   ok
```

Your original `~/.codex/auth.json` is backed up to `~/.codex/auth.json.bak` the
first time, plus a timestamped copy on every save. `codex-switch restore` puts
it back and leaves the store alone.

## Switching — `codex-switch`

```sh
codex-accounts login work    # or the shorthand form below - identical
codex-switch login work      # sign in to a new account, in its own home
codex-switch relogin work    # sign in again to an existing account, in place
codex-switch use work        # make 'work' the active account
codex-switch which           # -> work
codex-switch list            # all accounts, with health
codex-switch check work      # validate the stored credential
codex-switch check work --deep   # ask Codex itself whether it still works
codex-switch repair          # re-file credentials that ended up in the wrong account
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

## Completions

`zsh` and `bash` completions cover all three commands — subcommands, flags, and
**live account names** read from your store:

```console
$ codex-switch use <TAB>
personal  work

$ codex-accounts <TAB>
check  help  list  login  relogin  repair  restore  rm  run  save  shell-init  use  which
```

Homebrew installs them automatically. From source, they come with the shell
integration (`codex-accounts shell-init`), which puts the directory on `fpath`
for zsh and sources the bash file.

`--version` reports both numbers, since behaviour depends on how Codex stores
credentials:

```console
$ codex-accounts --version
codex-accounts 0.1.4
codex 0.146.0
```

Ours stays on the first line, so `--version | head -1` keeps working for scripts.

`codex-switch list --names` prints bare account names, one per line — that is
what the completions read, and it is the supported interface for scripting. The
decorated table from plain `list` is for humans and its columns are not a
contract.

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
- **A superseded credential cannot be detected structurally.** When a newer
  credential for the same account exists anywhere we can see — the shared home, a
  backup, another account directory — `use` and `codex-run` refuse and name it.
  Beyond that, only `check --deep` or a real request can tell.

This is also why `codex-switch` binds by symlink: a refresh writes through to the
account file, so the stored copy stays current instead of decaying into exactly
this failure.

### A bare `codex login` is the trap

The same write-through that keeps refreshes current also means a **manual**
`codex login` lands in the active account's file. Sign in as `personal` while
`work` is active and `work/auth.json` now holds a personal credential — symlink
intact, no warning — while personal's *own* stored copy is invalidated by that
very login. Two accounts broken at once.

So each account records the `account_id` it was saved with, in `account.json`
beside the credential. That is the ground truth; `account_id` read from the
credential cannot detect that the credential itself was swapped.

**What you get.** Before Codex is ever launched, `codex-run <name>` and
`codex-switch use <name>` refuse on either detectable failure:

```console
$ codex-run work
error: 'work' holds a different account than when it was saved
  expected 37c74df1-d851-4686-b73e-5373a131239a
  found    7d49d1ed-d93c-4e4e-aa0d-a0725c43b6c8
  that credential belongs to 'personal'
  most likely a bare 'codex login' wrote through the active symlink
  fix:  codex-switch repair

$ codex-run personal
error: 'personal' was invalidated by a later login
  its stored token predates a newer sign-in for the same account
  fix:  codex-switch relogin personal
```

`codex-switch repair` moves a misfiled credential to the account that owns it
(only if newer), clears the wrong one, and tells you which accounts need a fresh
sign-in. `--force` overrides any of these refusals.

**Both checks are offline** — identity drift and supersession are locally
provable, and making every launch pay for a network round-trip is not worth it.
A token revoked with no local evidence still fails at runtime; `check --deep` is
for when that is the question.

**Trust on first use.** An account saved before `account.json` existed adopts its
current identity the next time a command touches it. That means a store already
contaminated is blessed as correct — so if you suspect drift predates upgrading,
run `codex-switch check <name> --deep` on each account before relying on it.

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

## Troubleshooting `codex_apps` MCP failures

`codex_apps` is a remote MCP server that authenticates with your account token, so
it is the first thing to break — and it fails in two ways that look similar but
have nothing to do with each other.

**Credential — a stale token.** Named `token_invalidated`:

```
MCP client for `codex_apps` failed to start: HTTP 401
{ "code": "token_invalidated", "message": "Your authentication token has been invalidated." }
⚠ MCP startup incomplete (failed: codex_apps)
```

A later login for that account invalidated this copy. Persistent — it will fail
every time until you sign in again:

```sh
codex-switch check personal --deep    # confirms Codex rejects it
codex-switch relogin personal
```

**Network — a stalled connection.** No 401, no error code:

```
MCP startup interrupted. The following servers were not initialized:
  codex_apps
```

Transient. Your credential is fine; the connection to the connector endpoint
stalled. Confirm and move on:

```sh
CODEX_HOME=~/.codex-accounts/personal codex doctor | grep -iE 'websocket|auth '
```

`auth ✓` with `websocket ✗` is the network case — check VPN, proxy, firewall and
DNS. A retry usually succeeds. `codex-switch check <name> --deep` passing while
Codex still complains is the same signal.

The short version: **`token_invalidated` means relogin; anything else means retry.**

## Safety

- Never switches while `codex` is running — it would rewrite `auth.json` on
  exit and undo the switch. `--force` overrides.
- Never overwrites a saved account without `--force`.
- Never saves the active account under a second name by accident.
- Never discards a credential: a newer one in the shared home is adopted into
  its owning account, and anything unrecognised is backed up and reported.
- Never lets one ChatGPT account occupy two directories, which would make both
  copies invalid.
- Never launches Codex with a credential it can already prove is wrong or dead —
  it refuses with the fix instead of letting it fail as an opaque 401.
- Account names are restricted to `[A-Za-z0-9_-]`, so they cannot escape the
  store.
- Refuses to switch to a credential that fails its health check.

Your credentials live in `~/.codex-accounts/`, never in this repository.

## Development

```sh
bats test/            # 159 tests
shellcheck -x -P bin:.:completions bin/codex-accounts bin/codex-switch bin/codex-run \
  install.sh lib/common.sh test/clean-env.sh test/smoke-real.sh \
  shell/codex-accounts.sh completions/codex-accounts.bash
./test/clean-env.sh   # end-user simulation in a Docker container
./test/smoke-real.sh  # steps 3,5,6,7 against two real accounts (spends API calls)
```

Targets bash 3.2, the version macOS still ships. No associative arrays, no
`${var,,}`, no `readlink -f`. CI runs the suite on macOS and Linux, and once
more with `jq` and `python3` removed to exercise the fallback JSON reader.

## License

MIT
