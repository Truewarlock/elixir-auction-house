defmodule AuctionHouse.Auctions.ConstraintsTest do
  use AuctionHouse.DataCase, async: true

  import AuctionHouse.AccountsFixtures
  import AuctionHouse.AuctionsFixtures

  @max 100_000_000

  defp assert_violates(name, fun) do
    error = assert_raise Ecto.ConstraintError, fun
    assert error.constraint == name
  end

  describe "auctions" do
    setup do
      %{seller: user_fixture()}
    end

    for {constraint, field, bad, good} <- [
          {"auctions_title_length", :title, ["ab", String.duplicate("a", 101)],
           ["abc", String.duplicate("é", 100)]},
          {"auctions_description_length", :description, [String.duplicate("a", 5_001)],
           ["", String.duplicate("é", 5_000)]},
          {"auctions_start_price_range", :start_price, [-1, 0, 99, @max + 1], [100, @max]},
          {"auctions_increment_range", :increment, [-1, 0, 99, @max + 1], [100, @max]},
          {"auctions_duration_range", :duration_seconds, [59, 604_801], [60, 604_800]},
          {"auctions_counters_not_negative", :bid_count, [-1], [0]},
          {"auctions_counters_not_negative", :version, [-1], [0]}
        ] do
      for {value, index} <- Enum.with_index(bad) do
        test "#{constraint} rejects bad #{field} ##{index}", %{seller: seller} do
          assert_violates(unquote(constraint), fn ->
            auction_fixture(%{:seller_id => seller.id, unquote(field) => unquote(value)})
          end)
        end
      end

      test "#{constraint} accepts boundary values of #{field}", %{seller: seller} do
        for value <- unquote(good) do
          assert auction_fixture(%{:seller_id => seller.id, unquote(field) => value})
        end
      end
    end

    test "status must be a known value", %{seller: seller} do
      auction = auction_fixture(seller_id: seller.id)

      # Raw SQL, because Ecto.Enum would reject the value first.
      assert {:error, %Postgrex.Error{postgres: %{constraint: "auctions_status_valid"}}} =
               Repo.query("UPDATE auctions SET status = 'paused' WHERE id = $1", [
                 Ecto.UUID.dump!(auction.id)
               ])
    end

    test "current_price must be positive and within the limit", %{seller: seller} do
      leader = user_fixture()

      for price <- [-1, 0, @max + 1] do
        # A savepoint keeps the sandbox transaction usable after each failure.
        Repo.transaction(fn ->
          assert_violates("auctions_current_price_range", fn ->
            %AuctionHouse.Auctions.Auction{
              seller_id: seller.id,
              title: "Vintage camera",
              start_price: 1_000,
              increment: 100,
              duration_seconds: 60,
              current_price: price,
              leader_id: leader.id
            }
            |> Repo.insert!(mode: :savepoint)
          end)
        end)
      end
    end

    test "a price without a leader is rejected", %{seller: seller} do
      assert_violates("auctions_price_and_leader_together", fn ->
        auction_fixture(seller_id: seller.id, current_price: 1_000)
      end)
    end

    test "a leader without a price is rejected", %{seller: seller} do
      leader = user_fixture()

      assert_violates("auctions_price_and_leader_together", fn ->
        auction_fixture(seller_id: seller.id, leader_id: leader.id)
      end)
    end

    test "the seller must exist" do
      assert_violates("auctions_seller_id_fkey", fn ->
        auction_fixture(seller_id: Ecto.UUID.generate())
      end)
    end
  end

  describe "bids" do
    setup do
      auction = auction_fixture(status: :live)
      bidder = user_fixture()
      bid = bid_fixture(auction_id: auction.id, bidder_id: bidder.id)
      %{auction: auction, bidder: bidder, bid: bid}
    end

    test "amount is unique per auction", %{auction: auction} do
      assert_violates("bids_auction_id_amount_index", fn ->
        bid_fixture(auction_id: auction.id, bidder_id: user_fixture().id, auction_version: 2)
      end)
    end

    test "auction_version is unique per auction", %{auction: auction} do
      assert_violates("bids_auction_id_auction_version_index", fn ->
        bid_fixture(auction_id: auction.id, bidder_id: user_fixture().id, amount: 1_100)
      end)
    end

    test "request_id is unique per auction and bidder", context do
      assert_violates("bids_auction_id_bidder_id_request_id_index", fn ->
        bid_fixture(
          auction_id: context.auction.id,
          bidder_id: context.bidder.id,
          request_id: context.bid.request_id,
          amount: 1_100,
          auction_version: 2
        )
      end)
    end

    test "the unique values may repeat across auctions and bidders", context do
      other_auction = auction_fixture(status: :live)

      assert bid_fixture(
               auction_id: other_auction.id,
               bidder_id: context.bidder.id,
               request_id: context.bid.request_id
             )

      assert bid_fixture(
               auction_id: context.auction.id,
               bidder_id: user_fixture().id,
               request_id: context.bid.request_id,
               amount: 1_100,
               auction_version: 2
             )
    end

    for amount <- [-1, 0, @max + 1] do
      test "amount #{amount} is rejected", %{auction: auction, bidder: bidder} do
        assert_violates("bids_amount_range", fn ->
          bid_fixture(
            auction_id: auction.id,
            bidder_id: bidder.id,
            amount: unquote(amount),
            auction_version: 2
          )
        end)
      end
    end

    test "a bid cannot be updated", %{bid: bid} do
      assert_violates("bids_append_only", fn ->
        bid |> Ecto.Changeset.change(amount: 5_000) |> Repo.update!()
      end)
    end

    test "a bid cannot be deleted", %{bid: bid} do
      assert_violates("bids_append_only", fn -> Repo.delete!(bid) end)
    end
  end
end
