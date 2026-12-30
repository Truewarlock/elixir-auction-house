# Progress

| Phase | Status |
|---|---|
| 1. Project, accounts and schema | Passed 2026-12-30 |
| 2. Rules | Not started |
| 3. Processes and storage | Not started |
| 4. Failure and recovery | Not started |
| 5. Pages | Not started |
| 6. Browser check | Not started |
| 7. Load | Not started |
| 8. Delivery | Not started |

## Gate output

**Phase 1:** `mix ecto.reset && mix verify` exited 0. 153 tests passed; Credo and
Sobelow reported no findings. Elixir 1.20.5, OTP 28.5.0.11, Phoenix 1.8.19,
PostgreSQL 17.12, Windows 10.

## Decisions where the specification is silent

- The specification was renamed to `AGENTS.md`. `CLAUDE.md` only imports it.
  Phoenix's own generated `AGENTS.md` was skipped with `--no-agents-md`.
- Password hashing is `pbkdf2_elixir`, the generator's default on Windows.
- A trigger rejects updates and deletes on `bids`. `TRUNCATE` still works, for
  cleaning up tests that use real commits.
- The database also checks title and description length, and price, increment and
  duration ranges.
- Lengths are counted in Unicode code points, as PostgreSQL's `char_length` does.
- `increment` has the general upper limit of 100,000,000 cents.
- The Content-Security-Policy forbids inline scripts, so the theme script moved to
  `assets/js/theme.js`. Development-only tools under `/dev` get a looser policy.
- The generated `precommit` alias was replaced by `verify`.

## Deviations

None.

## Open questions

None.
