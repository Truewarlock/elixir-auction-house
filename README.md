# Auction House

A live auction website built with Elixir and Phoenix LiveView. People list items, bid in
real time and see every change at once. Each live auction is its own process: if one
crashes, the others don't notice, and it comes back with the correct price.

Demo only: no real payments.

![An auction page with the price, countdown, bid form and latest bids](docs/auction.png)

![The list of live auctions, ending soonest first](docs/list.png)

## Quick start

You need:

- Elixir 1.20 and Erlang/OTP 28. The exact versions are in `.tool-versions`.
- PostgreSQL 16 or later on `localhost:5432`, with user and password `postgres`. With
  Docker, `docker compose up -d` starts one.

```bash
mix setup
mix phx.server
```

Open <http://localhost:4000>. `mix setup` adds 20 auctions that end between 10 minutes and
7 days later, and three users: `seller@example.com`, `anna@example.com` and
`ben@example.com`, all with the password `demo-password`. Log in as Anna in one window and
as Ben in a private one to bid against yourself.

You can also register. In development, emails appear at
<http://localhost:4000/dev/mailbox>.

## How it works

```mermaid
flowchart TD
  App[Application supervisor] --> Infra[Repo, PubSub, Presence]
  App --> Registry[Registry: finds a process by auction ID]
  App --> Dyn[DynamicSupervisor]
  App --> Rec[Reconciler: starts missing auctions every 5 seconds]
  App --> Web[Endpoint and LiveViews]
  Dyn --> SupA[AuctionSupervisor A] --> A[Server A]
  Dyn --> SupB[AuctionSupervisor B] --> B[Server B]
```

- **The database is the source of truth.** A bid counts only once its transaction has
  committed. An auction's process puts bids in order and answers quickly, but its state can
  always be rebuilt.
- **Commit, then announce.** The order is always: commit, update the process, tell the
  viewers, answer the bidder.
- **Repeating is safe.** Each bid has a request ID. If the answer gets lost, the page asks
  again with the same ID and gets the original result. A bid is never placed twice.

The web layer calls only `AuctionHouse.Auctions`. The bidding rules are pure functions in
`lib/auction_house/auctions/rules.ex`.

### What happens when an auction crashes

1. Its supervisor restarts it, and it loads its state from the database.
2. If less than 30 seconds were left, it gets 30 seconds, so nobody loses their chance.
3. It announces the current state, so viewers see the right price even if the crash came
   between a commit and its announcement.
4. A bidder who was waiting for an answer sees "Checking your bid", then the real result.
5. After more than 3 crashes in 10 seconds, only this auction's supervisor gives up. The
   reconciler starts it again within 5 seconds.

Other auctions are not affected, because each has its own supervisor and restart limit. In
development, the "Crash this auction" button lets you try it. The event behind it is not
compiled into other environments.

## Bidding rules

- The first bid is at least the starting price. Later ones are at least the current price
  plus the minimum raise. Higher bids are allowed.
- You can't bid on your own auction, or while you are leading.
- A bid with less than 30 seconds left moves the end to 30 seconds from then.
- The time of a bid is when the auction's process handles it, not when you clicked.
- Only the seller can edit, publish or cancel, edit only drafts, and cancel a live auction
  only while it has no bids.

## Limits

- Amounts are in euros, up to €1,000,000. Auctions run from 1 minute to 7 days.
- Each user can make 5 bid attempts per second and have 20 live auctions.
- **Version 1 is designed for one node.** If two overlap, for example during a deployment, a
  version check in the database protects the data. Live updates would not reach users on
  the other node without clustering.
- **Production can't send email yet.** Registering and logging in by link need it, so choose
  a [Swoosh adapter](https://swoosh.hexdocs.pm) in `config/runtime.exs` before real use.

## Measured results

`scripts/load.exs` with 1,000 live auctions and 5,000 bidders on an Intel Core i9-9900K with
32 GB RAM and an NVMe SSD. The bidders, the app and PostgreSQL shared that computer. The
script calls `Auctions.place_bid` directly, without browsers or a network.

| | One bid per second each, 60 s | Two bids per second each, 20 s |
|---|---|---|
| Accepted bids per second | 4,801 | 6,919 |
| Rejected bids per second | 136 | 2,169 |
| Accepted bid, p50 / p99 | 1.4 ms / 31 ms | 32 ms / 89 ms |
| Rejected bid, p50 / p99 | 17 ms / 54 ms | 50 ms / 451 ms |
| Memory per auction server, average | 88 KiB | 93 KiB |

No process crashed, and afterwards every auction and every accepted bid was correct.
[PROGRESS.md](PROGRESS.md) has the commands, the remaining figures and what limits them.

## Tests

`mix verify` checks formatting, warnings, unused dependencies, Credo and Sobelow, and runs
all tests. The tests simulate a database outage on the test database, so the PostgreSQL
user must be a superuser, as `postgres` is.

The browser tests start the app themselves, on port 4100 with a separate database, and run
it in Chromium and Firefox. They take about two minutes.

```bash
cd e2e
npm install
npx playwright install chromium firefox
npx playwright test
```

## Production release

```bash
export MIX_ENV=prod
mix deps.get --only prod
mix assets.setup
mix assets.deploy
mix release

export SECRET_KEY_BASE=$(mix phx.gen.secret)
export DATABASE_URL=ecto://postgres:postgres@localhost/auction_house_prod
export PHX_HOST=localhost
mix ecto.create
_build/prod/rel/auction_house/bin/migrate
_build/prod/rel/auction_house/bin/server
```

`GET /health` answers `200` while the database can be reached, and `503` otherwise. On
Windows, run these commands in Git Bash and use `bin/migrate.bat` and `bin/server.bat`.

`PORT` (default 4000) and `POOL_SIZE` (default 10 database connections) are optional. In
production the app expects a proxy in front of it that handles HTTPS and sets
`X-Forwarded-Proto`.

The `Dockerfile` builds the same release. It and `docker-compose.yml` have not been tested
yet.
