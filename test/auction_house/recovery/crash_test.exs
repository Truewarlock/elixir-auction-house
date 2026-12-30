defmodule AuctionHouse.Recovery.CrashTest do
  use AuctionHouse.AuctionCase, async: false

  alias AuctionHouse.Auctions.AuctionSupervisor
  alias AuctionHouse.KillPoints

  describe "a server killed while handling a bid" do
    for {point, stored_before_retry} <- [
          before_transaction: 0,
          after_commit: 1,
          after_broadcast: 1
        ] do
      test "#{point}: retrying with the same request gives the right result" do
        %{auction: auction} = live_auction()
        [first, bidder, next] = scopes(3)
        {:ok, first_bid} = bid(first, auction, 1_000)
        pid = server!(auction)
        ref = Process.monitor(pid)
        request_id = Ecto.UUID.generate()

        KillPoints.arm(auction.id, unquote(point))
        assert bid(bidder, auction, 1_100, request_id) == {:error, :unknown_outcome}
        assert_receive {:DOWN, ^ref, :process, ^pid, :killed}

        {_auction, bids} = assert_stored(auction, [first_bid])
        assert length(bids) == 1 + unquote(stored_before_retry)

        assert {:ok, bid} = bid_until_known(bidder, auction, 1_100, request_id)
        assert {:ok, %{id: id}} = bid_until_known(bidder, auction, 1_100, request_id)
        assert id == bid.id
        assert {:ok, last} = bid_until_known(next, auction, 1_200)
        assert {%{version: 3}, [_, _, _]} = assert_stored(auction, [first_bid, bid, last])
      end
    end

    test "viewers still learn the price when it dies before announcing it" do
      %{auction: auction} = live_auction()
      [bidder] = scopes(1)
      :ok = Auctions.subscribe(auction.id)

      KillPoints.arm(auction.id, :after_commit)
      assert bid(bidder, auction, 1_500) == {:error, :unknown_outcome}
      assert_receive {:auction_updated, %{current_price: 1_500, version: 1}}, 2_000
    end
  end

  test "a server killed after closing still announces the result and is not restarted" do
    %{auction: auction} = live_auction()
    [bidder] = scopes(1)
    {:ok, bid} = bid(bidder, auction, 1_000)
    pid = server!(auction)
    supervisor = Process.monitor(AuctionHouse.Auctions.Registry.whereis(:supervisor, auction.id))
    :ok = Auctions.subscribe(auction.id)

    KillPoints.arm(auction.id, :after_commit)
    TestClock.set(auction.ends_at)
    fire_timer(pid)

    assert_receive {:auction_updated, %{status: :closed, version: 2}}, 2_000
    assert_receive {:DOWN, ^supervisor, :process, _pid, :shutdown}, 2_000
    assert {%{status: :closed}, [_]} = assert_stored(auction, [bid])
  end

  test "30 bidders keep all invariants while the server is killed ten times" do
    %{auction: auction} = live_auction()

    killer = fn ->
      :ok = Auctions.subscribe(auction.id)

      for _ <- 1..10 do
        # Kills right after a change or a reload, in the middle of the bidding.
        assert_receive {:auction_updated, _snapshot}, 5_000
        kill(auction)
      end

      []
    end

    bidders =
      for scope <- scopes(30), do: fn -> bid_repeatedly(scope, auction, 1_000, 5) end

    results = [killer | bidders] |> run_together() |> List.flatten()
    accepted = for {:ok, bid} <- results, do: bid
    assert length(accepted) > 1
    {_auction, bids} = assert_stored(auction, accepted)
    assert length(bids) == length(accepted)
  end

  describe "an auction that keeps crashing" do
    test "killed ten times in a row, it recovers and never affects another" do
      %{auction: broken} = live_auction()
      %{auction: healthy} = live_auction()
      [first, second, third] = scopes(3)
      {:ok, bid} = bid(first, broken, 1_000)
      reconciler = start_supervised!(Reconciler)
      healthy_pid = server!(healthy)
      dynamic_supervisor = Process.whereis(AuctionHouse.Auctions.DynamicSupervisor)

      accepted =
        for i <- 1..10 do
          kill(broken)
          bidder = if rem(i, 2) == 0, do: first, else: second
          assert {:ok, bid} = bid(bidder, healthy, 1_000 + i * 100)
          bid
        end

      # Fails after 15 seconds.
      assert {:ok, next} = bid_until_known(third, broken, 1_100)
      assert {%{current_price: 1_100}, [_, _]} = assert_stored(broken, [bid, next])

      assert server!(healthy) == healthy_pid
      assert Process.whereis(AuctionHouse.Auctions.DynamicSupervisor) == dynamic_supervisor
      assert Process.whereis(Reconciler) == reconciler
      assert_stored(healthy, accepted)
    end

    test "its supervisor gives up, and the reconciler brings it back within 15 seconds" do
      %{auction: auction} = live_auction()
      # With its normal interval of five seconds.
      :sys.get_state(start_supervised!(Reconciler))
      supervisor = AuctionHouse.Auctions.Registry.whereis(:supervisor, auction.id)
      ref = Process.monitor(supervisor)

      # Three restarts are allowed, so the fourth crash is one too many.
      for _ <- 1..4, do: kill(auction)
      assert_receive {:DOWN, ^ref, :process, ^supervisor, :shutdown}, 2_000

      wait_until(fn -> Server.whereis(auction.id) end)
      [bidder] = scopes(1)
      assert {:ok, bid} = bid(bidder, auction, 1_000)
      assert_stored(auction, [bid])
    end
  end

  # Kills the auction's current process, starting one first if there is none.
  defp kill(auction) do
    pid =
      wait_until(fn ->
        case AuctionSupervisor.ensure_server(auction.id) do
          {:ok, pid} -> pid
          {:error, _reason} -> nil
        end
      end)

    ref = Process.monitor(pid)
    Process.exit(pid, :kill)
    assert_receive {:DOWN, ^ref, :process, ^pid, _reason}, 1_000
  end
end
