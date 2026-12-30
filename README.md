# Auction House

A live auction website built with Elixir and Phoenix LiveView. The specification
is in [AGENTS.md](AGENTS.md); progress is in [PROGRESS.md](PROGRESS.md).

Demo only: no real payments.

## Quick start

You need the versions in `.tool-versions` and PostgreSQL 16 or later on
`localhost:5432` with user and password `postgres`.

```bash
mix setup
mix phx.server
```

Open <http://localhost:4000>. Login emails appear at <http://localhost:4000/dev/mailbox>.

Run every check with `mix verify`.

## Browser tests

These start the app themselves, on port 4100 with a separate database, and run it in
Chromium and Firefox. They take about two minutes.

```bash
cd e2e
npm install
npx playwright install chromium firefox
npx playwright test
```
