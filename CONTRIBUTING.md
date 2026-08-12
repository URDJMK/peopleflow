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

Every change to `main` goes through a pull request — enforced by branch
protection (L10), not just convention. `main` requires the `rust` CI check
to pass and blocks direct pushes, including from the repo owner; verified
live by attempting one and reading the server's `GH006` rejection.

### Comment prefixes

Ambiguous severity is the main reason reviews stall — a comment with no
prefix leaves the author guessing whether it's optional or a blocker. Every
review comment starts with one of:

- `nit:` — cosmetic, non-blocking. The author can ignore it and still merge.
- `question:` — I don't understand this yet. Answer before I can judge it.
- `suggestion:` — consider this alternative. Not required, worth weighing.
- `blocking:` — I will not approve until this changes.

### Small PRs

Keep changes under **~400 changed lines**. Review quality measurably falls
off past that size — reviewers start skimming instead of reading, and real
problems slip through. Split a large change into smaller, sequenced PRs
rather than asking for one careful read of a huge diff.

### Review SLA

First response within **one working day**. A blocked PR blocks a person —
even solo, treat your own future work as something waiting on this PR.

### Self-review, done right

Before marking a PR ready, read your own diff cold in GitHub's **Files
changed** tab — not in your editor, and not in the same sitting you wrote
the code. Reviewing what you just typed shows you what you *meant*;
reading it later, in the tab a real reviewer would actually use, shows you
what you *wrote*. Open PRs as **draft** while still in progress, and leave
real time before marking one ready — self-reviewing immediately defeats
the exercise.
