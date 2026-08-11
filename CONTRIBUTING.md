# Contributing to PeopleFlow

This is a solo learning project, but it follows real team conventions on
purpose — the habits are the point, not just the code.

## Branching

Three models are worth knowing, because you'll meet all three in the wild.

**GitFlow.** A permanent `develop` branch alongside `main`, plus `release/*`
and `hotfix/*` branches for each shipped version. It was invented for shipped
desktop software, where several old released versions might all need the same
security patch at once, weeks or months apart. Its own author has since said
most teams building web services shouldn't use it — the problem it solves
(multiple simultaneously-supported release versions) rarely exists for a
service you deploy continuously.

**GitHub Flow.** Branch off `main`, open a pull request, merge, deploy.
`main` is always deployable. No `develop`, no release branches — just
short-lived feature branches and one long-lived trunk.

**Trunk-based development.** The same shape as GitHub Flow, but branches live
under a day, sometimes under an hour. Anything not ready to ship hides behind
a **feature flag** rather than behind an unmerged branch, so integration
happens continuously instead of in one big merge at the end.

### The policy this repo actually follows

- Branch names: `<type>/<Lnn>-<slug>` — e.g. `feat/L14-structs`,
  `fix/ingest-header-drift`, `docs/adr-0002`. The type prefix matches
  Conventional Commits (L06); `Lnn` ties the branch back to a lesson when one
  applies.
- A branch lives **at most two days**. If it's still open after that, either
  finish it or split it — it should never accumulate weeks of drift from
  `main`.
- `main` is always green. Nothing merges to `main` without CI passing (L09
  onward) and, once branch protection exists (L10), without review.

**Why, with one engineer:** a long-lived branch doesn't protect anything —
there's no second person's work to isolate it from. All it does is hide your
own work from CI for longer, and turn what should be a small merge into a
rewrite once `main` has moved on underneath it. And the one problem GitFlow
actually solves — patching several old released versions at once — will never
apply here: this project has no old released versions to support. Short
branches merged often are simply less work, even solo.

## Commits

This repo follows [Conventional Commits](https://www.conventionalcommits.org/):
`type(scope): subject`, imperative mood, a body that explains *why* rather
than *what*. The full grammar and the complete list of types live in
[`.gitmessage`](.gitmessage) at the repo root — that file is the canonical
reference, so it isn't duplicated here.

To use it, run this once per clone (it writes to `.git/config`, which is
local and never committed, so every clone needs to run it themselves):

```sh
git config commit.template .gitmessage
```

## Secrets

This repo scans for accidentally committed secrets with
[gitleaks](https://github.com/gitleaks/gitleaks) via
[pre-commit](https://pre-commit.com), config in `.pre-commit-config.yaml` and
`.gitleaks.toml`. Like the commit template above, the hook itself lives in
`.git/hooks/`, which is local and never committed — every clone needs to
install it once:

```sh
brew install pre-commit gitleaks
pre-commit install
```

The hook only checks what's currently staged, so it can't catch something
already merged. Run `just secrets-scan` to audit the full commit history
instead — do this after cloning, and periodically, not just before a commit.

**`.gitignore` is not a security control.** It only stops a file from being
staged in the first place; it does nothing for a file already committed, a
screenshot, or a key pasted into a chat window. Real secrets live only in
`.env` (gitignored, never tracked) — never in `.env.example`, never in a
committed file, however "temporary" it seems at the time.

## Pull requests and review

Covered at L10 (branch protection, PR templates, self-review).
