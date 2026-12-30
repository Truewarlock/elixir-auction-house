defmodule AuctionHouse.Auctions.BiddingTest do
  use AuctionHouse.AuctionCase, async: false

  describe "place_bid/4" do
    test "stores a bid and updates the auction" do
      %{auction: auction} = live_auction()
      [bidder] = scopes(1)

      assert {:ok, %Bid{amount: 1_000, auction_version: 1} = bid} = bid(bidder, auction, 1_000)
      {stored, [_]} = assert_stored(auction, [bid])
      assert %{current_price: 1_000, bid_count: 1, version: 1} = stored
      assert stored.leader_id == bidder.user.id
      assert stored.ends_at == auction.ends_at
    end

    test "returns each kind of rejection" do
      %{auction: auction, seller: seller} = live_auction()
      [bidder] = scopes(1)

      assert bid(seller, auction, 1_000) == {:error, :own_auction}
      assert bid(bidder, auction, 999) == {:error, {:too_low, 1_000}}
      assert bid(bidder, auction, 0) == {:error, :invalid_amount}
      assert bid(bidder, auction, "1000") == {:error, :invalid_amount}
      assert {:ok, _} = bid(bidder, auction, 1_000)
      assert bid(bidder, auction, 2_000) == {:error, :already_leading}

      TestClock.set(auction.ends_at)
      assert bid(bidder, auction, 2_000) == {:error, :auction_ended}
    end

    test "rejects malformed and unknown IDs" do
      %{auction: auction} = live_auction()
      [bidder] = scopes(1)

      assert bid(bidder, %{id: "nonsense"}, 1_000) == {:error, :not_found}
      assert bid(bidder, %{id: Ecto.UUID.generate()}, 1_000) == {:error, :not_found}
      assert bid(bidder, auction, 1_000, "nonsense") == {:error, :invalid_request}
    end

    test "starts a missing process" do
      %{auction: auction} = live_auction()
      [bidder] = scopes(1)
      stop_auctions()
      assert Server.whereis(auction.id) == nil

      assert {:ok, _} = bid(bidder, auction, 1_000)
      assert is_pid(Server.whereis(auction.id))
    end
  end

  describe "concurrency" do
    test "200 bidders on one auction keep all invariants" do
      %{auction: auction} = live_auction()

      results =
        scopes(200)
        |> Enum.map(fn scope -> fn -> bid_repeatedly(scope, auction, 1_000, 5) end end)
        |> run_together()
        |> List.flatten()

      accepted = for {:ok, bid} <- results, do: bid
      assert length(accepted) > 1
      assert length(Enum.uniq_by(accepted, & &1.auction_version)) == length(accepted)

      {_auction, bids} = assert_stored(auction, accepted)
      assert length(bids) == length(accepted)
    end

    test "ten simultaneous bids of the same amount: exactly one is accepted" do
      %{auction: auction} = live_auction()

      results =
        scopes(10)
        |> Enum.map(fn scope -> fn -> bid_until_known(scope, auction, 1_000) end end)
        |> run_together()

      assert [{:ok, winner}] = Enum.filter(results, &match?({:ok, _}, &1))
      assert Enum.count(results, &(&1 == {:error, {:too_low, 1_100}})) == 9
      assert {_auction, [_]} = assert_stored(auction, [winner])
    end

    test "one request sent ten times at once is stored once" do
      %{auction: auction} = live_auction()
      [bidder] = scopes(1)
      request_id = Ecto.UUID.generate()

      results =
        run_together(
          for _ <- 1..10, do: fn -> bid_until_known(bidder, auction, 1_000, request_id) end
        )

      assert [{:ok, %{id: id}} | _] = results
      assert Enum.all?(results, &match?({:ok, %{id: ^id}}, &1))
      assert {_auction, [_]} = assert_stored(auction, [])
    end

    test "closing and bidding at the same moment never stores a late bid" do
      # Many small rounds, because each one gives the race a single chance.
      for _round <- 1..10 do
        TestClock.set(at(0))
        %{auction: auction} = live_auction()
        pid = server!(auction)
        ref = Process.monitor(pid)
        timer = timer_ref(pid)

        closing = fn ->
          TestClock.set(auction.ends_at)
          send(pid, {:end_timer, timer})
          []
        end

        bidding =
          for scope <- scopes(12), do: fn -> bid_repeatedly(scope, auction, 1_000, 3) end

        {before, later} = Enum.split(bidding, 6)
        results = (before ++ [closing] ++ later) |> run_together() |> List.flatten()

        assert_receive {:DOWN, ^ref, :process, ^pid, :normal}, 5_000
        {stored, bids} = assert_stored(auction, for({:ok, bid} <- results, do: bid))
        assert stored.status == :closed
        assert length(bids) == Enum.count(results, &match?({:ok, _}, &1))
      end
    end
  end

  # Bids the minimum, then the minimum named in each rejection.
  defp bid_repeatedly(_scope, _auction, _amount, 0), do: []

  defp bid_repeatedly(scope, auction, amount, tries) do
    result = bid_until_known(scope, auction, amount)

    case result do
      {:error, {:too_low, minimum}} ->
        [result | bid_repeatedly(scope, auction, minimum, tries - 1)]

      {:ok, bid} ->
        [result | bid_repeatedly(scope, auction, bid.amount + 100, tries - 1)]

      {:error, :already_leading} ->
        [result | bid_repeatedly(scope, auction, amount, tries - 1)]

      {:error, :auction_ended} ->
        [result]
    end
  end

  describe "repeating a request_id" do
    setup do
      %{auction: auction} = live_auction()
      [first, second] = scopes(2)
      request_id = Ecto.UUID.generate()
      {:ok, original} = bid(first, auction, 1_000, request_id)
      %{auction: auction, first: first, second: second, request_id: request_id, bid: original}
    end

    defp assert_repeats(context) do
      %{bid: %{id: id}} = context
      assert {:ok, %{id: ^id}} = bid(context.first, context.auction, 1_000, context.request_id)

      assert bid(context.first, context.auction, 9_000, context.request_id) ==
               {:error, :request_conflict}
    end

    test "returns the original while leading", context do
      assert_repeats(context)
    end

    test "returns the original after being outbid", context do
      {:ok, _} = bid(context.second, context.auction, 1_100)
      assert_repeats(context)
    end

    test "returns the original after closing", context do
      close(context.auction)
      assert Server.whereis(context.auction.id) == nil
      assert_repeats(context)
      assert bid(context.second, context.auction, 2_000) == {:error, :auction_ended}
      assert_stored(context.auction, [context.bid])
    end

    test "another bidder may use the same ID", context do
      assert {:ok, bid} = bid(context.second, context.auction, 1_100, context.request_id)
      assert bid.id != context.bid.id
    end
  end
end
