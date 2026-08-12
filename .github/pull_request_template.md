## What & why

<!-- What changed, and why. Link a lesson (Lnn) or issue if there is one. -->

## How to verify

<!-- Exact runnable commands a reviewer can copy-paste, not prose like
     "run the tests". Example:
     just db-up && cargo test -p pf-domain
     curl -s localhost:8081/healthz | jq -->

## Screenshots / output

<!-- Paste real command output or a screenshot. Only delete this section
     if there is genuinely nothing to show. -->

## Risk & rollback

<!-- What could this break, and how do you undo it if it does? -->

## Checklist

- [ ] Self-reviewed the diff on GitHub (Files changed tab), not just re-read it in the editor
- [ ] Tests added or updated
- [ ] Docs / ADR updated if this changes a decision
- [ ] No secrets, no `.env` — `just secrets-scan` run clean
