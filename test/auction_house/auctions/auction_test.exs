defmodule AuctionHouse.Auctions.AuctionTest do
  use AuctionHouse.DataCase, async: true

  alias AuctionHouse.Auctions.Auction

  @valid %{
    "title" => "Vintage camera",
    "start_price" => 1_000,
    "increment" => 100,
    "duration_seconds" => 3_600
  }

  defp changeset(attrs), do: Auction.draft_changeset(%Auction{}, Map.merge(@valid, attrs))

  test "accepts valid attributes" do
    assert changeset(%{}).valid?
  end

  test "never casts fields the seller must not control" do
    attrs = %{
      "seller_id" => Ecto.UUID.generate(),
      "leader_id" => Ecto.UUID.generate(),
      "status" => "live",
      "current_price" => 1,
      "bid_count" => 9,
      "version" => 9,
      "ends_at" => "2030-01-01T00:00:00Z"
    }

    assert changeset(attrs).changes == changeset(%{}).changes
  end

  test "rejects values outside the limits" do
    for {field, value} <- [
          {"title", "ab"},
          {"title", "  a  "},
          {"title", String.duplicate("a", 101)},
          {"description", String.duplicate("a", 5_001)},
          {"start_price", 99},
          {"start_price", 100_000_001},
          {"increment", 99},
          {"increment", 100_000_001},
          {"duration_seconds", 59},
          {"duration_seconds", 604_801}
        ] do
      errors = errors_on(changeset(%{field => value}))
      assert Map.has_key?(errors, String.to_existing_atom(field)), "#{field}: #{inspect(value)}"
    end
  end

  test "clearing the description stores an empty string" do
    changeset = Auction.draft_changeset(%Auction{description: "old"}, %{"description" => ""})
    assert Ecto.Changeset.get_field(changeset, :description) == ""
  end
end
