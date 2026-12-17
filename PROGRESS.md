# Progress

## Status

Phase 1 (feasibility spike) is in progress.

| Step | Status |
|---|---|
| 1. Image and core build | in progress |
| 2. Threading spike | not started |
| 3. Client spike | not started |
| 4. Service spike | not started |
| 5. Write-up and report | not started |

## Decisions and plan changes

- 2026-12-16: the user chose architecture (c) (`CLAUDE.md` D1), with all of Phase 1 in the first session.
- 2026-12-16: core pin `ef48663f`. Upstream master was checked with `git ls-remote` on this date and is still
  `ef48663f`, so the build uses the read-only sibling checkout, with no clone.
- 2026-12-16: Julia 1.13.5 is the newest stable release in `versions.json`. It is pinned with its sha256.

## Session log

### 2026-12-16 (session 1)
- Repo scaffold, image `localhost/rr-julia-dev` built (`scripts/podman.sh image`), `julia --version` reports
  1.13.5.
