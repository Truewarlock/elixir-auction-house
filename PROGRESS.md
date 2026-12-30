# Progress

| Phase | Status |
|---|---|
| 1. Project, accounts and schema | Passed 2026-12-30 |
| 2. Rules | Passed 2026-12-30 |
| 3. Processes and storage | Passed 2026-12-30 |
| 4. Failure and recovery | Passed 2026-12-30 |
| 5. Pages | Passed 2026-12-30 |
| 6. Browser check | Passed 2026-12-30 |
| 7. Load | Passed 2026-12-30 |
| 8. Delivery | Release gate passed 2026-12-30; see Deviations |

## Gate output

**Phase 1:** `mix ecto.reset && mix verify` exited 0. 153 tests passed; Credo and
Sobelow reported no findings. Elixir 1.20.5, OTP 28.5.0.11, Phoenix 1.8.19,
PostgreSQL 17.12, Windows 10.

**Phase 2:** `mix verify` exited 0 with 173 tests passed, including the property test
over 1,000 random bid sequences, which checks invariants 1 to 4 after every step. As
an extra check, eight deliberately broken copies of `Rules` each failed the tests.

**Phase 3:** `mix test test/auction_house/auctions --repeat-until-failure 30` exited 0;
all 31 runs (the first plus 30 repeats) passed with 91 tests each. `mix verify` exited 0
with 204 tests passed. As an extra check, isolated copies without the row lock, version
check, timer reference, or either repeated-request check each failed the tests. The row
lock first slipped through, so it now has a deterministic test.

**Phase 4:** `mix test test/auction_house/recovery --repeat-until-failure 20` exited 0;
all 21 runs passed with 11 tests each. `mix verify` exited 0 with 215 tests passed. The
Phase 3 gate was repeated after the server changed: 31 of 31 runs passed. The kill hook
is absent from the development build of `Auctions.Server`. As an extra check, isolated
copies without the announcement after loading, the recovery grace, or the reconciler's
error handling each failed the tests.

The outage test failed when six suites ran at once, because together they exceeded
PostgreSQL's limit of 100 connections. Run at most three copies in parallel.

**Phase 5:** `mix verify` exited 0 with 258 tests passed. They include the two-user
tests, the forged events, and the search of the HTML sent to each user for other
users' IDs and emails. The LiveView tests also passed 10 runs in a row, and the auction
and recovery tests 5. Pages were checked by eye in Chromium at desktop width and 360 px.

**Phase 6:** `npx playwright test` in `e2e/` exited 0 three times in a row, with 14 tests
passed each time: seven tests, each in Chromium and Firefox. `mix verify` exited 0 with
259 tests passed. Problems the browsers found, now fixed in the app: a click on "Bid" or
"Publish" before the live connection was up got lost, and form labels had too little
contrast.

**Phase 7:** `mix verify` exited 0 with 259 tests passed. The load test ran without
crashes, and all invariants held for all 1,000 auctions afterwards. They closed during
the test too, and every accepted bid was stored exactly once.

```bash
export MIX_ENV=prod SECRET_KEY_BASE=$(mix phx.gen.secret) \
  DATABASE_URL=ecto://postgres:postgres@localhost/auction_house_load
mix do ecto.create + ecto.migrate + run scripts/load.exs
mix run scripts/load.exs --interval 500 --seconds 20   # double rate
```

Intel Core i9-9900K (8 cores, 16 threads), 32 GB RAM, NVMe SSD, Windows 10. The bidders,
the app and PostgreSQL 17.12 (default settings, `fsync` on) shared this machine.

| 1,000 auctions, 5,000 bidders | One bid per second each, 60 s | Two bids per second each, 20 s |
|---|---|---|
| Accepted bids | 288,066 (4,801/s) | 138,371 (6,919/s) |
| Rejected: too low | 8,092 (135/s) | 43,282 (2,164/s) |
| Rejected: already leading, rate limit | 21, 16 | 15, 76 |
| Unknown outcomes | 0 | 0 |
| Accepted bid, p50 / p99 | 1.4 ms / 31 ms | 32 ms / 89 ms |
| Rejected bid, p50 / p99 | 17 ms / 54 ms | 50 ms / 451 ms |
| Wait for a database connection, p50 / p99 | 0.1 ms / 29 ms | 31 ms / 120 ms |
| Commit, p50 / p99 | 0.2 ms / 0.8 ms | 0.2 ms / 0.5 ms |
| Use of the Erlang schedulers | 13.8% | 20.2% |
| Memory per auction server, average / max | 88 KiB / 140 KiB | 93 KiB / 172 KiB |

The first column is the offered load, not the maximum. In the second, bids mostly wait
for one of the 10 database connections, not for the commit or the processor. Percentiles
are accurate to about 2%. The test calls `Auctions.place_bid` directly, so it leaves out
browsers, LiveView and the network, and it turns off the log line for each bid.

**Phase 8:** In a clean clone, `mix setup` and `mix ecto.reset && mix verify` exited 0, with
260 tests passed. The first release build failed there, because `mix assets.deploy` did not
compile the app first. After that fix, the README's production steps worked from a clean
production build: the release migrated its database, started, and answered `/health`.

In the running release a bid was accepted, and after a hard restart all 20 demo auctions
were back with the correct price. The crash event does not exist in it: a forged one ended
in "no function clause matching", and the auction carried on. `Auctions.crash_auction` and
the kill points are not in the compiled code either.

`mix verify` was not repeated after the last edits, to the `assets.deploy` alias, the README
and this file.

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
- Rejected bids are answered from the process state. The caller then looks up the
  `request_id`, so check 1 still wins, without queueing reads in the auction process.
- After `:stale`, nothing was saved, so `place_bid` waits for the reloaded process and
  tries once more. A bid still queued when its auction closes gets `:unknown_outcome`;
  the retry then returns `:auction_ended`.
- Malformed IDs return `:not_found` (auction) or `:invalid_request` (request).
- `newest_bid` in a snapshot is null when the change was not a bid.
- `auctions/events.ex` (topics and snapshots) and `auctions/registry.ex` (names) were
  added to the listed structure.
- Tests with auction processes use an ordinary connection pool and real commits, then
  empty the tables.
- The limits of 5 bids per second and 20 live auctions come with section 10 in Phase 5.
- A process announces the committed state when it loads (`:loaded`), also for an auction
  that is no longer live. Otherwise a crash between commit and broadcast would leave
  viewers with an old price, or an auction that never appears closed.
- The outage test makes PostgreSQL refuse connections to the test database and drops
  the existing ones. The test user must be a superuser, as the default one is.
- The bid limit counts attempts per second of the clock, so up to 10 can fall within one
  second that spans two of them. It is off in tests, except in the test of the limit.
- The LiveView creates the `request_id`, because it is the client of `Auctions`. While
  the outcome is unknown it asks again every 500 ms.
- Publishing locks the seller's user row, so simultaneous publications can't pass the
  limit of 20 live auctions.
- Auctions that were never published, and unknown IDs, give everyone else a 404.
- The page never names the seller. A closed auction shows its price, not who won it.
- Bid times are shown in UTC.
- "My auctions" and "My bids" are not paged.
- Login and confirmation links are left out of the request log, because their paths
  contain tokens. Emails and tokens are hidden when a user is printed in a crash report.
- `money.ex` and `auctions/rate_limiter.ex` were added to the listed structure.
- The bid, publish, cancel and crash buttons stay disabled until the page is connected.
- The browser tests run the app in the development environment, because they need the
  crash button and the mailbox. Their database, `auction_house_e2e`, is recreated for
  each run. `DATABASE_NAME` selects the development database.
- The lost connection is a small proxy that closes the browser's network connections.

- `mix assets.deploy` compiles first, because Phoenix extracts some CSS while compiling.
  Without it, the release could not be built from a clean clone.
- `GET /health` answers 200 or 503, depending on the database. It is excluded from the
  HTTPS redirect and from the request log.
- The demo data has three users with a public password. It does nothing if there are
  users already.

## Deviations

- Section 13 asks for all eight gates from a clean clone. Gates 1, 2 and 5 (through
  `mix verify`) and the release passed there. Gates 3, 4 and 6 were started there but
  stopped before they finished, and gate 7 was not run there. All of them passed in the
  working copy, in their own phases.

## Known limitations

- `Dockerfile` and `docker-compose.yml` are untested, because Docker is not installed on
  the development computer. The GitHub Actions workflow has never run.
- Production has no mail adapter, so registering and logging in by link don't work there
  until one is configured in `config/runtime.exs`.
- Version 1 is designed for one node. Live updates don't reach users on another node.
- The markup of the "Crash this auction" button is still in the page template of a
  release, but it is never shown, and its event handler does not exist.

## Open questions

None.
