defmodule AuctionHouse.Auctions.Bid do
  @moduledoc """
  An accepted bid. Rows are append-only: the database rejects updates and deletes.
  """

  use Ecto.Schema

  alias AuctionHouse.Accounts.User
  alias AuctionHouse.Auctions.Auction

  @type t :: %__MODULE__{}

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "bids" do
    field :amount, :integer
    field :request_id, Ecto.UUID
    field :auction_version, :integer

    belongs_to :auction, Auction
    belongs_to :bidder, User

    timestamps(type: :utc_datetime_usec, updated_at: false)
  end
end
