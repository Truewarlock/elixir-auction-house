defmodule AuctionHouse.AuctionsFixtures do
  @moduledoc """
  Rows inserted directly, bypassing changesets, so tests can reach the
  database constraints.
  """

  import AuctionHouse.AccountsFixtures

  alias AuctionHouse.Auctions.{Auction, Bid}
  alias AuctionHouse.Repo

  def auction_fixture(attrs \\ %{}) do
    attrs = Map.new(attrs)
    seller_id = Map.get_lazy(attrs, :seller_id, fn -> user_fixture().id end)

    %Auction{
      seller_id: seller_id,
      title: "Vintage camera",
      start_price: 1_000,
      increment: 100,
      duration_seconds: 3_600
    }
    |> struct!(Map.delete(attrs, :seller_id))
    |> Repo.insert!()
  end

  def bid_fixture(attrs) do
    %Bid{amount: 1_000, request_id: Ecto.UUID.generate(), auction_version: 1}
    |> struct!(attrs)
    |> Repo.insert!()
  end
end
