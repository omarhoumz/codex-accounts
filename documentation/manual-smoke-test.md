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

### 1. Real sign-in and save

```sh
codex login                    # browser flow, account A
codex-switch save personal
codex-switch list
```

- [ ] `list` shows `personal`, mode `chatgpt`, health `ok`
- [ ] `~/.codex/auth.json` is a symlink into `~/.codex-accounts/personal/`
- [ ] `~/.codex/auth.json.bak` exists if you had a credential before

### 2. A second real account

```sh
codex logout
codex login                    # browser flow, account B
codex-switch save work
```

- [ ] `save work` succeeds — it must **not** complain about `personal`
      (this is the marker-vs-symlink bug; it should be fixed)
- [ ] `codex-switch list` shows both, both `ok`

### 3. Switching actually changes identity

```sh
codex-switch use personal && codex login status
codex-switch use work     && codex login status
```

- [ ] Each reports the account you expect — not the same one twice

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

- [ ] Refused, with an explanation
- [ ] `codex-switch use work --force` overrides it

### 7. Restore

```sh
codex-switch restore
```

- [ ] `~/.codex/auth.json` is a regular file again, matching the backup
- [ ] `~/.codex-accounts/` still holds both accounts
- [ ] Plain `codex` works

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
