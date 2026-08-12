# Runbook: secret rotation

Written 2026-08-12, in calm conditions, for exactly this reason: at 2am,
nobody invents a correct five-step procedure from scratch. This is the one
you follow instead.

**The rule the whole runbook exists to enforce: a leaked key is only fixed
by rotation, never by deletion.** Deleting the line and committing "remove
key" leaves the old value one `git show` away forever — every clone, every
fork, every cached view still has it. Rotation is the only fix. Rotate
first, investigate after — investigating doesn't change whether rotation is
needed, so it must never come before it.

## Trigger for this run

Three live keys — `SEOUL_API_KEY`, `DATA_GO_KR_KEY`, and the
`SGIS_CONSUMER_KEY`/`SGIS_CONSUMER_SECRET` pair — were pasted into a chat
session during this project (2026-08-11). Chat transcripts are not a secure
vault. This is a completely normal, low-severity event with a standard
response, not an emergency.

## Steps

### 1. Revoke and regenerate at the issuer — first, always

Three consoles, all three, no exceptions:

- [x] Seoul Open Data Plaza (openapi.seoul.go.kr) — revoke `SEOUL_API_KEY`, generate new
- [x] data.go.kr → 마이페이지 → the application backing `DATA_GO_KR_KEY` — regenerate
- [x] SGIS console — rotate **both** `SGIS_CONSUMER_KEY` and `SGIS_CONSUMER_SECRET`
      together; they're a pair, not two independent keys

*(Only the account owner can do this step — it requires logging into each
portal directly. Completed 2026-08-12 by the account owner; not
independently verified by tooling in this session — `.env` was not
inspected or modified here, so the post-rotation checklist below stays
unchecked until it's actually run against the new values.)*

### 2. Check history — done 2026-08-12

Searched for the exact literal old key values (not pattern matching —
`git log --grep` searches commit *messages*; this searches commit
*content*, which is what actually matters here):

```sh
git log -p -S'<first 8 chars of old key>' --all
```

Result: **all four values (Seoul, data.go.kr, SGIS key, SGIS secret) — zero
matches, in any commit, ever.** None of the real keys touched a tracked
commit at any point. This matches L07's broader `just secrets-scan` result
(21 commits, 0 pattern-based leaks) with a stronger, literal-string check.

### 3. If it had entered history — not needed this run

Not applicable: step 2 found nothing to rewrite. If it ever is needed:
`git filter-repo` (`brew install git-filter-repo`) rewrites history to
remove the blob — **but rotation from step 1 still happens regardless**,
because forks, clones, and GitHub's own cached blob views keep the old
object reachable even after a rewrite of this repo's own history.

### 4. Verify with a liveness-checking scanner — done 2026-08-12

```sh
docker run --rm -v "$PWD:/repo" trufflesecurity/trufflehog:latest \
  git file:///repo --only-verified
```

TruffleHog's distinguishing trick over gitleaks: it calls the issuer to ask
whether a found credential *still works*, not just whether it's shaped like
one.

Result: 3 "verified" findings, all false positives, all harmless — Python
test function names (`test_build_profiles_averages_by_dow_hour`, etc.) from
the old superseded product-plan doc (`docs/plans/2026-08-10-peopleflow.md`,
deleted from the working tree but still reachable via full-history scan)
coincidentally matched the **Lob** (postal/print API) test-key detector
shape. Lob's test-mode keys are deliberately low-stakes and loosely
validated, which is almost certainly why the endpoint didn't reject the
garbage string cleanly. No real secret involved — confirmed by reading the
structured finding (detector, raw match, file, commit), not by trusting the
summary line.

**Lesson carried forward:** "Verified: true" from a scanner means "the
regex matched and the issuer's endpoint didn't clearly reject it" — not
"this is definitely a real, sensitive secret." Read the actual finding
before reacting to it either way.

### 5. Platform-level push protection — blocked, documented honestly

Attempted via `gh api -X PATCH repos/URDJMK/peopleflow ...`:

```
{"message":"Secret scanning is not available for this repository.","status":"422"}
```

**Confirmed, not assumed:** GitHub push protection for private repositories
is unavailable on any personal account plan, at any price — it requires a
GitHub Team or Enterprise organization plus the paid GitHub Advanced
Security (Secret Protection) add-on. There is no settings toggle to find;
the platform genuinely does not offer this to a private repo on a personal
plan. Verified 2026-08-12 via GitHub's own documentation and community
discussion, not assumed from memory.

**Accepted gap, with a revisit condition** (same shape as an ADR): we do
not have server-side push protection right now. What stands in for it:
the local pre-commit hook (L07, bypassable but fast and forward-looking),
`just secrets-scan` (broader, full-history, run periodically), and this
runbook's discipline. **Revisit if:** this repo ever goes public (push
protection becomes free immediately), or a paid GitHub plan is adopted for
another reason and the add-on becomes available anyway.

## Post-rotation verification

- [ ] `curl` the Seoul API with the **old** key → authentication error
- [ ] `curl` the Seoul API with the **new** key (from `.env`) → real rows
- [ ] `.env` updated with all four new values; `.env.example` unchanged
      (placeholders only, as always)
- [ ] `just secrets-scan` still exits 0
