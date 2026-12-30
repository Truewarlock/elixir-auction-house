defmodule AuctionHouse.Repo.Migrations.CreateAuctionsAndBids do
  use Ecto.Migration

  def change do
    create table(:auctions, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :seller_id, references(:users, type: :binary_id), null: false
      add :title, :text, null: false
      add :description, :text, null: false, default: ""
      add :status, :text, null: false, default: "draft"
      add :start_price, :bigint, null: false
      add :increment, :bigint, null: false
      add :duration_seconds, :integer, null: false
      add :current_price, :bigint
      add :leader_id, references(:users, type: :binary_id)
      add :bid_count, :integer, null: false, default: 0
      add :ends_at, :utc_datetime_usec
      add :closed_at, :utc_datetime_usec
      add :version, :bigint, null: false, default: 0

      timestamps(type: :utc_datetime_usec)
    end

    create index(:auctions, [:status, :ends_at])
    create index(:auctions, [:seller_id])

    create constraint(:auctions, :auctions_status_valid,
             check: "status IN ('draft', 'live', 'closed', 'cancelled')"
           )

    create constraint(:auctions, :auctions_title_length,
             check: "char_length(title) BETWEEN 3 AND 100"
           )

    create constraint(:auctions, :auctions_description_length,
             check: "char_length(description) <= 5000"
           )

    create constraint(:auctions, :auctions_start_price_range,
             check: "start_price BETWEEN 100 AND 100000000"
           )

    create constraint(:auctions, :auctions_increment_range,
             check: "increment BETWEEN 100 AND 100000000"
           )

    create constraint(:auctions, :auctions_duration_range,
             check: "duration_seconds BETWEEN 60 AND 604800"
           )

    create constraint(:auctions, :auctions_current_price_range,
             check: "current_price BETWEEN 1 AND 100000000"
           )

    create constraint(:auctions, :auctions_price_and_leader_together,
             check: "(current_price IS NULL) = (leader_id IS NULL)"
           )

    create constraint(:auctions, :auctions_counters_not_negative,
             check: "bid_count >= 0 AND version >= 0"
           )

    create table(:bids, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :auction_id, references(:auctions, type: :binary_id), null: false
      add :bidder_id, references(:users, type: :binary_id), null: false
      add :amount, :bigint, null: false
      add :request_id, :binary_id, null: false
      add :auction_version, :bigint, null: false

      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create unique_index(:bids, [:auction_id, :amount])
    create unique_index(:bids, [:auction_id, :auction_version])
    create unique_index(:bids, [:auction_id, :bidder_id, :request_id])
    create index(:bids, [:bidder_id])

    create constraint(:bids, :bids_amount_range, check: "amount BETWEEN 1 AND 100000000")

    # Bids are append-only. TRUNCATE does not fire row triggers, so tests that
    # use real commits can still clean up.
    execute(
      """
      CREATE FUNCTION bids_append_only() RETURNS trigger LANGUAGE plpgsql AS $$
      BEGIN
        RAISE EXCEPTION 'bids are never updated or deleted'
          USING ERRCODE = 'check_violation', CONSTRAINT = 'bids_append_only';
      END;
      $$
      """,
      "DROP FUNCTION bids_append_only()"
    )

    execute(
      """
      CREATE TRIGGER bids_append_only BEFORE UPDATE OR DELETE ON bids
      FOR EACH ROW EXECUTE FUNCTION bids_append_only()
      """,
      "DROP TRIGGER bids_append_only ON bids"
    )
  end
end
