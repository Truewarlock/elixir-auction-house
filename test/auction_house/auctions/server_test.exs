defmodule AuctionHouse.Auctions.ServerTest do
  use AuctionHouse.AuctionCase, async: false

  describe "the end timer" do
    test "closes the auction at its end and stops the process" do
      %{auction: auction} = live_auction()
      [bidder] = scopes(1)
      {:ok, bid} = bid(bidder, auction, 1_000)
      close(auction)

      {stored, _bids} = assert_stored(auction, [bid])
      assert %{status: :closed, version: 2} = stored
      assert stored.closed_at == auction.ends_at
      assert Rules.result(stored) == {:won, bidder.user.id}
    end

    test "is set again when it fires early" do
      %{auction: auction} = live_auction()
      pid = server!(auction)
      ref = timer_ref(pid)
      TestClock.set(at(3_599))
      send(pid, {:end_timer, ref})

      assert timer_ref(pid) != ref
      assert reload(auction).status == :live
    end

    test "an old message after an extension does not close the auction" do
      %{auction: auction} = live_auction()
      [bidder] = scopes(1)
      pid = server!(auction)
      old = timer_ref(pid)

      TestClock.set(at(3_590))
      {:ok, bid} = bid(bidder, auction, 1_000)
      assert reload(auction).ends_at == at(3_620)

      # Even past the new end, only the current timer may close the auction.
      for time <- [at(3_600), at(3_700)] do
        TestClock.set(time)
        send(pid, {:end_timer, old})
        assert %{auction: %{status: :live}} = :sys.get_state(pid)
        assert reload(auction).status == :live
      end

      close(auction)
      assert {%{status: :closed}, _} = assert_stored(auction, [bid])
    end

    test "is a real timer" do
      # The clock says 20 ms are left, so the real timer must fire by itself.
      %{auction: auction} = live_auction()
      stop_auctions()
      ends_at = DateTime.add(at(30), 20, :millisecond)
      Repo.update_all(from(a in Auction, where: a.id == ^auction.id), set: [ends_at: ends_at])
      :ok = Auctions.subscribe(auction.id)
      TestClock.set(at(0))
      :sys.get_state(start_supervised!(Reconciler))
      pid = server!(auction)
      ref = Process.monitor(pid)

      TestClock.set(DateTime.add(ends_at, -20, :millisecond))
      fire_timer(pid)
      :sys.get_state(pid)
      TestClock.set(ends_at)
      assert_receive {:DOWN, ^ref, :process, ^pid, :normal}, 2_000
      assert_received {:auction_updated, %{status: :closed}}
    end
  end

  describe "a changed database version" do
    test "makes the server reload, and the bid is judged by the new state" do
      %{auction: auction} = live_auction()
      [first, second, third] = scopes(3)
      pid = server!(auction)
      ref = Process.monitor(pid)

      # Another node with its own process accepts a bid.
      other = save_directly(auction, first, 5_000)
      assert {:ok, _} = other

      assert bid(second, auction, 1_000) == {:error, {:too_low, 5_100}}
      assert_receive {:DOWN, ^ref, :process, ^pid, :stale}
      assert server!(auction) != pid

      assert {:ok, bid} = bid(third, auction, 5_100)
      assert {%{version: 2}, [_, _]} = assert_stored(auction, [bid, elem(other, 1)])
    end

    test "a retry of a bid stored elsewhere returns that bid" do
      %{auction: auction} = live_auction()
      [bidder] = scopes(1)
      {:ok, %{id: id} = bid} = save_directly(auction, bidder, 1_000)

      # This process does not know the bid yet, so only the transaction can tell.
      assert {:ok, %{id: ^id}} = bid(bidder, auction, 1_000, bid.request_id)
      assert {%{version: 1}, [_]} = assert_stored(auction, [bid])
    end

    test "never closes an auction that was extended elsewhere" do
      %{auction: auction} = live_auction()
      [bidder] = scopes(1)
      pid = server!(auction)
      ref = Process.monitor(pid)
      TestClock.set(at(3_590))
      {:ok, _} = save_directly(auction, bidder, 1_000)

      TestClock.set(at(3_600))
      fire_timer(pid)
      assert_receive {:DOWN, ^ref, :process, ^pid, :stale}
      assert reload(auction).status == :live
    end
  end

  describe "Store, between connections" do
    test "only one of several bids decided from the same version is saved" do
      %{auction: auction} = live_auction()

      results =
        scopes(8)
        |> Enum.with_index(fn scope, i ->
          fn -> save_directly(auction, scope, 1_000 + i * 100) end
        end)
        |> run_together()

      assert [{:ok, bid}] = Enum.filter(results, &match?({:ok, _}, &1))
      assert Enum.count(results, &(&1 == {:error, :stale})) == 7
      assert {_auction, [_]} = assert_stored(auction, [bid])
    end

    test "a write waits for the row lock and then sees the committed change" do
      closing = fn auction, _bidder ->
        {:ok, changes} = Rules.close(auction, auction.ends_at)
        Store.save(auction, changes)
      end

      bidding = fn auction, bidder -> save_directly(auction, bidder, 1_000) end

      for write <- [closing, bidding] do
        %{auction: auction} = live_auction()
        [bidder] = scopes(1)

        {:ok, task} =
          Repo.transact(fn ->
            # Holds the row, with a change that others cannot see yet.
            Repo.update_all(from(a in Auction, where: a.id == ^auction.id), set: [version: 1])
            task = Task.async(fn -> write.(auction, bidder) end)
            await_blocked_connection()
            {:ok, task}
          end)

        assert Task.await(task) == {:error, :stale}
        assert %{status: :live, version: 1, bid_count: 0} = reload(auction)
      end
    end

    test "closing and bidding from the same version: exactly one is saved" do
      for _round <- 1..10 do
        TestClock.set(at(0))
        %{auction: auction} = live_auction()
        [bidder] = scopes(1)
        {:ok, closing} = Rules.close(auction, auction.ends_at)

        results =
          run_together([
            fn -> Store.save(auction, closing) end,
            fn -> save_directly(auction, bidder, 1_000) end
          ])

        assert Enum.count(results, &(&1 == {:error, :stale})) == 1
        assert_stored(auction, for({:ok, bid} <- results, do: bid))
      end
    end
  end

  # Waits until PostgreSQL reports a connection waiting for a lock.
  defp await_blocked_connection(checks \\ 200) do
    query = """
    SELECT count(*) FROM pg_stat_activity
    WHERE datname = current_database() AND wait_event_type = 'Lock'
    """

    # Statistics are otherwise frozen for the length of a transaction.
    Repo.query!("SELECT pg_stat_clear_snapshot()")

    case Repo.query!(query).rows do
      [[0]] when checks > 0 ->
        Process.sleep(10)
        await_blocked_connection(checks - 1)

      [[count]] ->
        assert count > 0, "the write never waited for the lock"
    end
  end

  defp save_directly(auction, scope, amount) do
    now = TestClock.now()

    attempt = %{bidder_id: scope.user.id, amount: amount, request_id: Ecto.UUID.generate()}
    {:ok, changes} = Rules.check_bid(auction, attempt, nil, now)
    Store.save_bid(auction, attempt, changes, now)
  end

  describe "updates" do
    test "carry the full snapshot after the commit" do
      %{auction: auction} = live_auction()
      %{id: id, ends_at: ends_at} = auction
      [bidder] = scopes(1)
      :ok = Auctions.subscribe(id)
      :ok = Auctions.subscribe_list()

      {:ok, bid} = bid(bidder, auction, 1_500)
      assert_receive {:auction_updated, snapshot}
      assert_receive {:auction_listed, :price_changed, ^snapshot}

      assert snapshot == %{
               auction_id: id,
               status: :live,
               current_price: 1_500,
               bid_count: 1,
               minimum_bid: 1_600,
               ends_at: ends_at,
               version: 1,
               newest_bid: Map.take(bid, [:id, :bidder_id, :amount, :inserted_at])
             }

      close(auction)
      assert_receive {:auction_updated, %{status: :closed, version: 2, newest_bid: nil}}
      assert_receive {:auction_listed, :closed, %{auction_id: ^id}}
    end

    test "are not sent for rejected or repeated bids" do
      %{auction: auction} = live_auction()
      [bidder] = scopes(1)
      request_id = Ecto.UUID.generate()
      {:ok, _} = bid(bidder, auction, 1_000, request_id)
      :ok = Auctions.subscribe(auction.id)

      {:error, _} = bid(bidder, auction, 2_000)
      {:ok, _} = bid(bidder, auction, 1_000, request_id)
      refute_received {:auction_updated, _}
    end
  end
end
