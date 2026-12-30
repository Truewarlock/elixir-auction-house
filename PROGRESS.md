# Progress

| Phase | Status |
|---|---|
| 1. Project, accounts and schema | Passed 2026-12-30 |
| 2. Rules | Passed 2026-12-30 |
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

**Phase 2:** `mix verify` exited 0 with 173 tests passed, including the property test
over 1,000 random bid sequences, which checks invariants 1 to 4 after every step. As
an extra check, eight deliberately broken copies of `Rules` each failed the tests.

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
- Publishing leaves `version` at 0; the first change after it makes it 1.
- An amount that is not an integer from 1 to 100,000,000 is `:invalid_amount`; any
  other amount under the minimum is `:too_low`. If the minimum passes the limit, no
  further bid is possible and the leader wins at the end.
- A live auction can only be cancelled before `ends_at`. Seller actions check
  ownership first: `:not_seller`, then `:not_draft`, `:auction_ended` or `:has_bids`.

## Deviations

None.

## Open questions

None.
