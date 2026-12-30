defmodule AuctionHouse.Recovery.OutageTest do
  use AuctionHouse.AuctionCase, async: false

  describe "restarting the application" do
    setup do
      Application.put_env(:auction_house, :start_reconciler, true)

      on_exit(fn ->
        Application.put_env(:auction_house, :start_reconciler, false)
        _ = Supervisor.terminate_child(AuctionHouse.Supervisor, Reconciler)
        _ = Supervisor.delete_child(AuctionHouse.Supervisor, Reconciler)
      end)
    end

    test "recovers every live auction with the correct price" do
      auctions = for _ <- 1..20, do: live_auction().auction
      [first, second] = scopes(2)

      bids =
        for {auction, i} <- Enum.with_index(auctions) do
          {:ok, bid} = bid(first, auction, 1_000 + i)
          bid
        end

      restart_application()

      for {auction, bid} <- Enum.zip(auctions, bids) do
        wait_until(fn -> Server.whereis(auction.id) end)
        assert %{auction: %{version: 1} = state} = :sys.get_state(server!(auction))
        assert {state.current_price, state.leader_id} == {bid.amount, first.user.id}
        assert reload(auction).ends_at == auction.ends_at

        assert {:ok, next} = bid(second, auction, bid.amount + 100)
        assert_stored(auction, [bid, next])
      end
    end

    test "an auction whose end passed meanwhile gets 30 seconds, then closes" do
      %{auction: auction} = live_auction()
      [first, second] = scopes(2)
      {:ok, bid} = bid(first, auction, 1_000)

      :ok = Application.stop(:auction_house)
      TestClock.set(at(7_200))
      {:ok, _} = Application.ensure_all_started(:auction_house)

      wait_until(fn -> Server.whereis(auction.id) end)
      server!(auction)
      assert %{status: :live, version: 2} = stored = reload(auction)
      assert stored.ends_at == at(7_230)

      TestClock.set(at(7_200 + 1))
      assert {:ok, next} = bid(second, auction, 1_100)
      close(auction)
      assert {%{status: :closed} = closed, [_, _]} = assert_stored(auction, [bid, next])
      assert Rules.result(closed) == {:won, second.user.id}
      assert closed.closed_at == at(7_231)
    end

    defp restart_application do
      :ok = Application.stop(:auction_house)
      {:ok, _} = Application.ensure_all_started(:auction_house)
    end
  end

  describe "a database outage" do
    setup do
      config = Repo.config()
      options = Keyword.take(config, [:username, :password, :hostname, :port])
      admin = start_supervised!({Postgrex, [database: "postgres"] ++ options})
      database = config[:database]
      # Runs even if the test fails, or nothing could connect any more.
      on_exit(fn -> allow_connections(options, database) end)
      %{admin: admin, database: database}
    end

    test "confirms no bid falsely, and bidding resumes afterwards", context do
      %{auction: auction} = live_auction()
      [first | bidders] = scopes(21)
      {:ok, first_bid} = bid(first, auction, 1_000)
      reconciler = start_supervised!({Reconciler, interval: 100})
      application = Process.whereis(AuctionHouse.Supervisor)

      requests =
        for {scope, i} <- Enum.with_index(bidders),
            do: {scope, 1_100 + i * 100, Ecto.UUID.generate()}

      # Some bids are in progress when the database goes away.
      in_progress =
        Task.async(fn ->
          requests
          |> Enum.map(fn {scope, amount, id} -> fn -> bid(scope, auction, amount, id) end end)
          |> run_together()
        end)

      stop_database(context)
      early = Task.await(in_progress, 45_000)

      during =
        run_together(
          for scope <- bidders,
              do: fn -> bid(scope, auction, 50_000, Ecto.UUID.generate()) end
        )

      assert Enum.all?(during, fn {:error, reason} ->
               reason in [:unknown_outcome, :temporarily_unavailable]
             end)

      # A round of the reconciler during the outage fails, but it keeps running.
      send(reconciler, :reconcile)
      assert %{interval: 100} = :sys.get_state(reconciler, 15_000)

      start_database(context)
      confirmed = for {:ok, bid} <- early, do: bid

      # Every request can now be resolved with its original ID.
      resolved =
        for {scope, amount, id} <- requests,
            {:ok, bid} <- [bid_until_known(scope, auction, amount, id)],
            do: bid

      [last] = scopes(1)
      minimum = Rules.minimum_bid(reload(auction))
      assert {:ok, final} = bid_until_known(last, auction, minimum)

      {_auction, bids} = assert_stored(auction, [first_bid, final] ++ confirmed ++ resolved)
      assert length(bids) == length(resolved) + 2
      refute Enum.any?(bids, &(&1.amount == 50_000))

      assert Process.whereis(Reconciler) == reconciler
      assert Process.whereis(AuctionHouse.Supervisor) == application
    end

    # Refuses new connections and drops the current ones, like a stopped server.
    defp stop_database(%{admin: admin, database: database}) do
      Postgrex.query!(admin, ~s(ALTER DATABASE "#{database}" ALLOW_CONNECTIONS false), [])

      Postgrex.query!(
        admin,
        "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname = $1",
        [database]
      )
    end

    defp start_database(%{admin: admin, database: database}),
      do: Postgrex.query!(admin, ~s(ALTER DATABASE "#{database}" ALLOW_CONNECTIONS true), [])

    defp allow_connections(options, database) do
      {:ok, admin} = Postgrex.start_link([database: "postgres"] ++ options)
      allow = ~s(ALTER DATABASE "#{database}" ALLOW_CONNECTIONS true)
      # Must succeed eventually, or the test database stays closed.
      wait_until(fn -> match?({:ok, _}, Postgrex.query(admin, allow, [])) end)
      GenServer.stop(admin)
      wait_until(fn -> match?({:ok, _}, Repo.query("SELECT 1")) end)
    end
  end
end
