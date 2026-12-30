# AGENTS.md: elixir-auction-house

Build a live auction website in Elixir with Phoenix LiveView. Users list items, bid in real time and see every change instantly. Each live auction is its own process. If one crashes, the others are unaffected and it recovers with the correct price.

This file is the specification. MUST and MUST NOT are hard requirements.

## 1. Working rules

1. Do the phases in section 12 in order. Start a phase only when the previous gate passes.
2. Run the gate commands yourself. Never report a gate as passed without running it.
3. MUST NOT weaken, skip or delete a test, or reduce its iterations, to pass a gate.
4. A test that fails occasionally is a real bug. MUST NOT rerun until it passes. MUST NOT use `Process.sleep` to hide a race; wait for a message or a condition with a time limit.
5. Commit once per phase: `phase N: <summary>`. Do not push or deploy.
6. Keep `PROGRESS.md` updated: phase status, gate output summary, deviations and open questions.
7. If this file is silent on a detail, choose the simplest option and record it.
8. If two requirements conflict, or a gate still fails after three different approaches, stop and report what you tried.
9. Check the documentation of the installed library versions before using an API. Phoenix and LiveView have changed over time, and older examples are often wrong.

## 2. Scope

**Build:** accounts, creating and publishing auctions, live bidding, automatic closing, late-bid extension, viewer counts, "my bids" and "my auctions" pages, crash recovery.

**Do not build:** real payments, shipping, image uploads, chat, automatic maximum bids, scheduled starts, reserve prices, email notifications beyond login, admin pages, a JSON API, or multi-node clustering.

No real money is involved. Show "Demo: no real payments" in the page footer.

## 3. Setup

- Elixir 1.20 on Erlang/OTP 28. Pin both in `.tool-versions`.
- Current stable Phoenix with LiveView, Ecto and PostgreSQL 16 or later. Commit `mix.lock`.
- Generate the project: `mix phx.new . --app auction_house --binary-id`
- Generate accounts: `mix phx.gen.auth Accounts User users --live`
- Extra dependencies, development and test only: `stream_data`, `credo`, `sobelow`.
- MUST NOT add a job queue, Redis, a state-machine library or a JavaScript framework.

```
lib/auction_house/
  auctions.ex                    public API; the web layer calls only this
  auctions/auction.ex            Ecto schema
  auctions/bid.ex                Ecto schema
  auctions/rules.ex              pure bidding rules
  auctions/store.ex              database transactions
  auctions/server.ex             GenServer, one per live auction
  auctions/auction_supervisor.ex supervisor, one per live auction
  auctions/reconciler.ex         starts missing auction processes
  clock.ex                       current time, replaceable in tests
lib/auction_house_web/live/      LiveViews
test/  scripts/  README.md  PROGRESS.md
```

`mix verify` MUST be an alias that runs all of these in the test environment and fails if any fails:

```bash
mix format --check-formatted
mix compile --warnings-as-errors
mix deps.unlock --check-unused
mix credo --strict
mix sobelow --exit
mix test
```

Sobelow findings may be ignored only one at a time, with a written reason.

## 4. The two rules that matter most

**1. The database is the source of truth.** A bid counts only after its transaction commits. The process is a fast, ordered gatekeeper whose state can always be rebuilt from the database.

**2. Commit, then announce.** The order is always: commit, update process state, broadcast, reply. MUST NOT broadcast something that isn't committed.

## 5. Data model

**auctions**

| Column | Type | Notes |
|---|---|---|
| `id` | UUID | |
| `seller_id` | UUID | References users |
| `title` | text | 3 to 100 characters |
| `description` | text | Up to 5,000 characters, plain text |
| `status` | text | `draft`, `live`, `closed`, `cancelled` |
| `start_price` | bigint | Cents, at least 100 |
| `increment` | bigint | Cents, at least 100 |
| `duration_seconds` | integer | 60 to 604,800 |
| `current_price` | bigint | Null until the first bid |
| `leader_id` | UUID | Null until the first bid |
| `bid_count` | integer | Default 0 |
| `ends_at` | utc_datetime_usec | Set when published |
| `closed_at` | utc_datetime_usec | |
| `version` | bigint | Default 0; increases by 1 on every change after publishing |

**bids**

| Column | Type | Notes |
|---|---|---|
| `id` | UUID | |
| `auction_id`, `bidder_id` | UUID | |
| `amount` | bigint | Cents |
| `request_id` | UUID | Created by the client for each bid attempt |
| `auction_version` | bigint | Version this bid produced |
| `inserted_at` | utc_datetime_usec | |

**Database constraints**
- Check constraints for status, positive amounts, and `current_price` and `leader_id` being both null or both set.
- Unique: `(auction_id, amount)`, `(auction_id, auction_version)` and `(auction_id, bidder_id, request_id)`.
- Index: `(status, ends_at)`.
- Bids are never updated or deleted.

Money is always an integer number of cents. MUST NOT use floats. Use one currency, euro. Limit any amount to 100,000,000 cents.

## 6. Auction rules

Put the rules in `Rules` as pure functions: no processes, database or clock calls. Pass the time in.

**States**

```
draft --publish--> live --time runs out--> closed
  |                  |
  +----cancel--------+----cancel, only with zero bids----> cancelled
```

- Only the seller can edit, publish or cancel. Only drafts can be edited.
- Publishing sets `ends_at = now + duration_seconds`.
- A closed auction with bids is won by `leader_id`; one without bids is unsold.

**Checking a bid.** Use this order and return the first failure:

| Order | Check | Error |
|---|---|---|
| 1 | Same bidder and `request_id` already stored | Same amount: return the original success. Different amount: `:request_conflict` |
| 2 | Auction is live and `now < ends_at` | `:auction_ended` |
| 3 | Bidder is not the seller | `:own_auction` |
| 4 | Bidder is not already leading | `:already_leading` |
| 5 | Amount is within the limits | `:invalid_amount` |
| 6 | Amount is at least the minimum | `{:too_low, minimum}` |

Check 1 MUST come first. Otherwise a retry of a successful bid would wrongly return `:already_leading`.

**Minimum bid:** `start_price` with no bids, otherwise `current_price + increment`. Higher amounts are allowed.

**Late-bid extension:** if a bid is accepted with less than 30 seconds left, set `ends_at` to 30 seconds from now.

**Bid time** is when the auction process handles the message, not when the user clicked. Say so on the help page.

## 7. Processes

```
Application supervisor
  Repo, PubSub, Presence, Endpoint, ...
  Registry (unique keys)
  DynamicSupervisor
    AuctionSupervisor for auction A   (temporary)
      Auctions.Server A               (transient, significant)
    AuctionSupervisor for auction B   (temporary)
      Auctions.Server B
  Reconciler
```

Start the Registry, DynamicSupervisor and Reconciler after Repo and PubSub, and before Endpoint.

**Why there is a supervisor for each auction.** A supervisor's restart limit covers all of its children together. If every auction sat directly under one DynamicSupervisor, a few crashes in one broken auction could exceed the limit and take down all auctions.

- `AuctionSupervisor`: `max_restarts: 3`, `max_seconds: 10`, `auto_shutdown: :any_significant`. It stops by itself when its auction ends normally.
- `Server`: `restart: :transient`, `significant: true`, registered by auction ID through the Registry.
- If a server keeps failing, only its own supervisor gives up. The reconciler tries again later.

**Reconciler.** At startup and every 5 seconds, query live auctions and start any that have no process. Starting one that already exists is not an error. If the database is unavailable, log it and retry on the next round; MUST NOT crash in a loop.

### Server

- `init/1` returns `{:ok, state, {:continue, :load}}`, so loading doesn't block the supervisor.
- State: the auction fields needed by `Rules`, the current timer reference and the clock module. MUST NOT keep the full bid history.
- **Load:** read the auction. If it isn't live, stop with `:normal`.
- **Recovery grace:** if a live auction is loaded with less than 30 seconds left, or its end has already passed, set `ends_at` to 30 seconds from now, save it and broadcast. Bidders must not lose their chance because of a crash or outage.
- **Timer:** when `ends_at` changes, cancel the old timer and create a new one with a new unique reference inside its message. Ignore messages with an old reference, because a cancelled timer may already have sent one.
- When the timer fires early, set it again for the remaining time.
- **Close:** save the closed state, broadcast, stop with `:normal`. If saving fails, stop with an error and let recovery handle it.
- Cancelling a live auction also goes through the server, so it can't race with a bid.

### Saving a bid

In one transaction:

1. Lock the auction row with `FOR UPDATE`.
2. Look for an existing bid with the same `request_id`.
3. Check that the row is live and its `version` equals the version in the process state.
4. Insert the bid.
5. Update price, leader, count, `ends_at` and version.

If the version differs, another process changed the auction, which can happen while two releases overlap during a deployment. Return `:stale`, stop the server and let it reload.

After an unexpected database error, the process can't know whether the commit happened. It MUST stop and reload instead of continuing with old state.

### Calling the server

`Auctions.place_bid(scope, auction_id, amount, request_id)` returns `{:ok, bid}`, `{:error, reason}` or `{:error, :unknown_outcome}`.

| What happens | Result |
|---|---|
| No process, and the auction is live | Start it, retry once, then `:temporarily_unavailable` |
| No process, and the auction is not live | `:auction_ended`, unless this `request_id` is already stored; then its original result |
| Timeout after 5 seconds, or the process dies during the call | `:unknown_outcome` |

After `:unknown_outcome`, the caller may retry with the **same** `request_id`. A new bid attempt always gets a new one.

Take the bidder from the authenticated scope. MUST NOT accept a user ID from the browser.

## 8. Real-time updates

- Topic `auction:<id>` carries a full public snapshot after every change: price, bid count, minimum bid, `ends_at`, status and version, plus the newest bid.
- Topic `auctions` carries published, closed, cancelled and price changes for the list page.
- A LiveView **subscribes first, then loads from the database**. The other order can miss an update between the two.
- Ignore any snapshot whose version is not newer than the one shown.
- Subscribe only when `connected?(socket)` is true.
- Reconnecting runs `mount` again, which reloads the current state.
- A missed or failed broadcast MUST NOT affect whether a bid counts.

**Viewer count** uses Phoenix Presence. Count one per user, or one per session for guests. Show only the number, never who is watching.

## 9. Pages

| Page | Access | Content |
|---|---|---|
| `/` | Everyone | Live auctions, ending soonest first, 24 per page |
| `/auctions/:id` | Everyone; drafts only for the seller | Price, countdown, bid form, last 20 bids, viewer count |
| `/auctions/new`, `/auctions/:id/edit` | Seller | Form |
| `/me/auctions` | Logged in | Own auctions by status, with results |
| `/me/bids` | Logged in | Leading, outbid, won and lost |
| `/help` | Everyone | Bidding rules in plain language |

**Bidding interface**
- A button for the minimum bid and a field for a higher amount.
- Run the bid with `start_async`, so the page stays responsive during the call.
- Disable the form while a bid is being sent. If the outcome is unknown, reload the auction and show "Checking your bid", then retry with the same `request_id`.
- Parse amounts as text into cents. Accept `12`, `12.5`, `12,50`. Reject anything with more than two decimals.
- Show clear states: leading, outbid, won, lost, ended.
- If the price changes while someone is typing, keep what they typed and update the minimum.

**Countdown.** A small JavaScript hook calculates the time from `ends_at` and a server time sent with each update, so a wrong clock on the user's device doesn't matter. It is only a display; the server decides when an auction ends. MUST NOT send a server message every second.

**Anonymous bidders.** Show "Bidder 1", "Bidder 2" in order of first bid, and "You" for the current user. MUST NOT put another user's ID or email in the page.

**Accessibility.** Meet WCAG 2.2 AA. Announce price changes politely to screen readers, and never by colour alone. Announce the countdown only at 60 and 10 seconds. The layout works at 360 px wide.

## 10. Security

- Check permissions in `Auctions`, not only in the interface. LiveView events can be sent by hand.
- Treat every event parameter as untrusted, including hidden fields and IDs.
- Limit each user to 5 bid attempts per second across all their tabs, using an ETS counter. Return `:rate_limited`.
- Limit each user to 20 live auctions.
- Descriptions are plain text. MUST NOT use `raw/1`.
- Never create atoms from user input.
- Log auction IDs, bid outcomes and durations. MUST NOT log emails, session tokens or login links.

**Crash button.** In development only, the auction page has a "Crash this auction" button that kills its process. Exclude the event handler at **compile time** in other environments, not just the button, and test that it's absent.

## 11. Testing rules

- `Clock` is a behaviour. Tests supply a clock they can move, and close auctions by sending the timer message themselves. No test waits for real auction time to pass, except the end-to-end check in Phase 6.
- Auction processes need access to the test database connection. Pass it explicitly with `Ecto.Adapters.SQL.Sandbox.allow/3`, or use shared mode with `async: false` when processes restart.
- Do not start the reconciler automatically in tests; start it where needed.
- Tests that check locking or commits between connections MUST use real commits, not one shared sandbox transaction. Clean up afterwards.
- Use `start_supervised!` and `Process.monitor`.

**Invariants.** Check these after every property and crash test:

1. `current_price` equals the highest stored bid, and `leader_id` is its bidder.
2. `bid_count` equals the number of stored bids.
3. Ordered by `auction_version`, each amount is at least the previous one plus the increment.
4. No two consecutive bids are from the same bidder.
5. Every bid reported as successful is stored exactly once.
6. No bid is stored after the auction closed.

## 12. Phases and gates

Every gate includes `mix verify`.

### Phase 1: project, accounts and schema
Generate the project and accounts, add migrations, constraints and the alias. Test each constraint by trying to break it.

**Gate:** `mix ecto.reset && mix verify`

### Phase 2: rules
Implement `Rules`. Test each row of the error table, the order of checks, and exact boundaries: the minimum minus one cent, exactly 30 seconds left, exactly at `ends_at`.

**Gate:** a property test with 1,000 random bid sequences keeps invariants 1 to 4 in memory.

### Phase 3: processes and storage
Implement `Store`, `Server`, the supervisors, the reconciler and `place_bid`.

Required tests:
- 200 concurrent bidders on one auction: all invariants hold, and each accepted bid has a different version.
- Ten simultaneous bids of the same amount: exactly one is accepted.
- Repeating a `request_id` returns the original result, including after the auction has closed.
- An old timer message after an extension doesn't close the auction.
- A changed database version makes the server reload.
- Closing and bidding at the same moment never break invariant 6.

**Gate:** `mix test test/auction_house/auctions --repeat-until-failure 30`. This flag stops at the first failure; all 30 runs must pass.

### Phase 4: failure and recovery
- Kill a server at each of these points: before the transaction, after the commit but before the broadcast, and after the broadcast but before the reply. All invariants hold, and retrying with the same `request_id` gives the right result.
- Kill one auction's server 10 times in a row. Another auction keeps the **same process ID** and still accepts bids. The first one recovers within 15 seconds.
- Stop and restart the application with live auctions; all of them recover.
- An auction whose end passed during downtime gets its 30 seconds of grace, then closes.
- Make the database fail for a while; no bid is falsely confirmed, and bidding resumes afterwards.

Add the kill points through a test-only hook that is compiled out in production.

**Gate:** `mix test test/auction_house/recovery --repeat-until-failure 20`

### Phase 5: pages
Build section 9 and the security rules in section 10.

LiveView tests with two connected users: one bids and both see the new price; the first sees "outbid"; an extension updates both; closing shows won and lost. Test forged events: bidding on your own auction, editing someone else's, viewing a draft, and sending a user ID.

**Gate:** all of these pass. Search the HTML sent to one user and find no other user's ID or email.

### Phase 6: browser check
With Playwright for development only, run real browsers against the running app:
- Two users bid against each other on a 60-second auction until it closes.
- Crash the auction with the development button; the price is still correct and bidding continues.
- Disconnect one browser, bid from the other, reconnect; the first shows the current price.
- Set one browser's clock wrong by an hour; the countdown is still correct.
- Complete a bid using only the keyboard, and run `axe` with no serious or critical issues.

Disable nothing in the app to make these pass. Keep Playwright in its own `e2e/` folder.

**Gate:** all pass three times in a row.

### Phase 7: load
Write `scripts/load.exs`: 1,000 live auctions and 5,000 simulated bidders calling `Auctions.place_bid` for 60 seconds, each under its own user. Report accepted and rejected bids per second, p50 and p99 latency, memory per auction process and database pool wait time.

**Gate:** no crashes, all invariants hold for all auctions afterwards, and results are saved in `PROGRESS.md` with the CPU and command. There is no speed target; if p99 is above 500 ms, explain the bottleneck using measurements.

### Phase 8: delivery
- README: quick start, screenshot, process diagram, "what happens when an auction crashes", rules, limits and measured results.
- `docker-compose.yml` for PostgreSQL, a release Dockerfile, a health endpoint, and seed data with 20 auctions ending at different times.
- GitHub Actions running `mix verify`.
- State that version 1 is designed for one node. The version check protects the data if two overlap, but live updates would not reach users on the other node without clustering.
- MUST NOT estimate numbers.

**Gate:** follow the README from a clean clone, then build and start the production release. Confirm that the crash event doesn't exist in it.

## 13. Definition of done

- [ ] All eight gates pass from a clean clone
- [ ] Killing any auction process never loses or duplicates a confirmed bid, proven by tests
- [ ] A crashing auction never affects another, proven by tests
- [ ] The web layer never calls `Repo`, `Store` or `Server` directly
- [ ] `PROGRESS.md` lists every deviation and known limitation

## 14. Later ideas

Do not build these now: automatic maximum bids, image uploads, scheduled starts, several nodes with clustering, notifications.
