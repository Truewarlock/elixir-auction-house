import Config

# Only in tests, remove the complexity from the password hashing algorithm
config :pbkdf2_elixir, :rounds, 1

# Configure your database
#
# The MIX_TEST_PARTITION environment variable can be used
# to provide built-in test partitioning in CI environment.
# Run `mix help test` for more information.
config :auction_house, AuctionHouse.Repo,
  username: "postgres",
  password: "postgres",
  hostname: "localhost",
  database: "auction_house_test#{System.get_env("MIX_TEST_PARTITION")}",
  pool: Ecto.Adapters.SQL.Sandbox,
  pool_size: System.schedulers_online() * 2

# We don't run a server during test. If one is required,
# you can enable the server option below.
config :auction_house, AuctionHouseWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: 4002],
  secret_key_base: "AfIt2jZM/Ydq4zDumVU9zpwjaNHzRPLOtfE2d7YuOSxn2h4L2yDHRjnG9qoYfs6W",
  server: false

# Tests move the clock and start the reconciler themselves
config :auction_house,
  clock: AuctionHouse.TestClock,
  start_reconciler: false,
  kill_points: true,
  # Tests of the limit set it themselves
  bids_per_second: :infinity

# In test we don't send emails
config :auction_house, AuctionHouse.Mailer, adapter: Swoosh.Adapters.Test

# Disable swoosh api client as it is only required for production adapters
config :swoosh, :api_client, false

# Print only warnings and errors during test
config :logger, level: :warning

# Initialize plugs at runtime for faster test compilation
config :phoenix, :plug_init_mode, :runtime

# Enable helpful, but potentially expensive runtime checks
config :phoenix_live_view,
  enable_expensive_runtime_checks: true

# Sort query params output of verified routes for robust url comparisons
config :phoenix,
  sort_verified_routes_query_params: true
