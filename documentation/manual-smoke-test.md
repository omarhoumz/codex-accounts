# Manual smoke test

Everything else is automated. These checks need two real Codex accounts, a
browser sign-in and, for one of them, patience — so they are done by hand,
before a release or after a change to the switching logic.

Automated coverage lives in `bats test/`, `test/clean-env.sh` and CI. Do not
duplicate it here.

## Before you start

- Two Codex accounts you can sign in to.
- `codex` installed and on PATH.
- If you already use Codex: note that step 1 backs up your existing credential
  to `~/.codex/auth.json.bak`, and `codex-switch restore` undoes everything.

---

### 1. First real account

```sh
codex-switch login personal    # browser flow, account A
codex-switch use personal
codex-switch list
```

- [ ] `list` shows `personal`, mode `chatgpt`, health `ok`
- [ ] `~/.codex/auth.json` is a symlink into `~/.codex-accounts/personal/`

### 2. A second real account

**Sign out of ChatGPT in your browser first**, or this re-authorizes account A.

```sh
codex-switch login work        # browser flow, account B
```

- [ ] No warning about signing in as the same account as `personal`
- [ ] `codex-switch list` shows both, both `ok`
- [ ] The two differ:
      `for a in personal work; do jq -r .tokens.account_id ~/.codex-accounts/$a/auth.json; done`

Do **not** use `codex logout && codex login` here. That routes the login through
the shared home and strands the stored copy — the rotation bug that
`documentation/design.md` records.

### 2b. Both accounts actually work

Structural health checks cannot see an invalidated token; only a real request can.

```sh
cd /tmp
CODEX_HOME=~/.codex-accounts/personal codex exec --skip-git-repo-check "reply with exactly: OK" </dev/null
CODEX_HOME=~/.codex-accounts/work     codex exec --skip-git-repo-check "reply with exactly: OK" </dev/null
```

- [ ] Both print `OK`
- [ ] Neither reports `token_invalidated` or `MCP startup incomplete`

### 2c. A stranded credential is adopted, not discarded

The regression check for the original bug, using real tokens.

```sh
codex-switch use personal
shasum ~/.codex-accounts/personal/auth.json          # note it
codex logout && codex login                          # sign in as personal again
codex-switch use work                                # must adopt, not discard
shasum ~/.codex-accounts/personal/auth.json          # must have CHANGED
```

- [ ] `use work` prints `adopted the newer credential ... into 'personal'`
- [ ] personal's hash changed — the fresh token was filed, not thrown away
- [ ] `codex-switch use personal` then a `codex exec` still works, no 401

### 2d. The bare `codex login` guard

Requires the shell snippet sourced: `source ~/git/codex-accounts/shell/codex-accounts.sh`

```sh
codex login          # must be refused with direction to codex-switch
codex logout         # must be refused
codex login status   # must still work, it is read-only
codex exec --skip-git-repo-check "reply OK" </dev/null   # passes through
```

- [ ] `codex login` prints "managed by codex-accounts" and exits non-zero
- [ ] `codex login status` still reports who you are
- [ ] Other subcommands are unaffected

Then the detection layer, in a shell WITHOUT the snippet (a fresh terminal):

```sh
codex-switch use work
command codex login      # sign in as personal, deliberately, through the symlink
codex-run work           # must refuse, not launch
codex-switch repair --yes
```

- [ ] `codex-run work` refuses with "holds a different account than when it was saved"
- [ ] It names `personal` as the owner of that credential
- [ ] `repair` moves the credential to `personal` and tells you to relogin `work`
- [ ] `codex-switch relogin work` restores a working `work`

This one deliberately breaks an account to prove the guard fires. Skip it if you
would rather not spend two logins.

### 3. Switching actually changes identity

`codex login status` prints only `Logged in using ChatGPT` for an OAuth account —
no email, no account id — so it cannot tell the two apart. Compare `account_id`:

```sh
for a in personal work; do
  jq -r '.tokens.account_id' ~/.codex-accounts/$a/auth.json
done
codex-switch use personal && jq -r '.tokens.account_id' ~/.codex/auth.json
codex-switch use work     && jq -r '.tokens.account_id' ~/.codex/auth.json
```

- [ ] The two accounts have different `account_id`s
- [ ] The id read through `~/.codex/auth.json` follows the switch
- [ ] `codex login status` succeeds in both cases

Automatable — `test/smoke-real.sh` covers this.

### 4. Token refresh writes through the symlink

The one thing no automated test can prove, because it needs a real token to
actually rotate. Do this over a working session rather than in one sitting.

```sh
codex-switch use personal
shasum ~/.codex-accounts/personal/auth.json     # note it
# ...use codex normally for a while, long enough for a refresh...
shasum ~/.codex-accounts/personal/auth.json     # compare
```

- [ ] The hash changed — the refresh reached the account file
- [ ] `~/.codex/auth.json` is still a symlink, not replaced by a regular file
- [ ] `codex-switch use work && codex-switch use personal` still works
      afterwards, with no re-login

If the hash never changes but Codex is clearly still working, the refresh is
being written somewhere else and the symlink premise needs re-checking against
that version of Codex.

### 5. Concurrency

Two terminals, at the same time:

```sh
# terminal 1
codex-run personal

# terminal 2
codex-run work
```

- [ ] Both run simultaneously, neither signs the other out
- [ ] `codex resume` in terminal 1 shows only `personal` history
- [ ] After quitting both, `codex-switch which` is unchanged

### 6. The running-Codex interlock

With a Codex session open in another terminal:

```sh
codex-switch use work
```

- [ ] Refused, and the message names the pid holding it up
- [ ] `codex-switch use work --force` overrides it

Note that "running" means any process named `codex` — a lingering
`codex mcp-server`, an orphaned child, or the desktop app all count, not just an
interactive session. That is why the refusal prints the pids.

**Never `pkill -x codex` to clear the way.** It will kill your own interactive
sessions. Identify the pid from the message and quit that session, or use
`--force`.

### 7. Restore

```sh
codex-switch restore
```

- [ ] `~/.codex/auth.json` is a regular file again, matching the backup
- [ ] `~/.codex-accounts/` still holds both accounts

`restore` returns the *file*, not necessarily a working credential: if the backup
predates a later login for that account, rotation has already invalidated it. That
is expected, not a failure. Recover with `codex-switch use <name>`.

### 8. Brew install (after a release)

On a machine that has never had the repo cloned:

```sh
brew install omarhoumz/tap/codex-accounts
codex-switch --version
codex-switch list
brew uninstall codex-accounts
```

- [ ] Version matches the release tag
- [ ] `list` runs — proves `lib/common.sh` was found next to the installed
      scripts, the one thing the formula can get wrong
- [ ] Uninstall leaves `~/.codex-accounts/` intact
