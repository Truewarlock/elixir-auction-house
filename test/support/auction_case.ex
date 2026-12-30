defmodule AuctionHouse.AuctionCase do
  @moduledoc """
  For tests with auction processes. Never async.

  They use an ordinary connection pool and real commits instead of the sandbox,
  because one shared sandbox transaction would hide locking and commit bugs.
  Processes are stopped and all tables emptied after each test.
  """

  use ExUnit.CaseTemplate

  import AuctionHouse.AuctionInvariants

  alias AuctionHouse.Accounts.{Scope, User}
  alias AuctionHouse.Auctions
  alias AuctionHouse.Auctions.{Auction, Bid, Server}
  alias AuctionHouse.Repo
  alias AuctionHouse.TestClock
  alias Ecto.Adapters.SQL.Sandbox

  @dynamic_supervisor AuctionHouse.Auctions.DynamicSupervisor
  @start ~U[2030-01-01 12:00:00.000000Z]

  using do
    quote do
      import AuctionHouse.AuctionCase
      import AuctionHouse.AuctionInvariants
      import Ecto.Query

      alias AuctionHouse.Auctions
      alias AuctionHouse.Auctions.{Auction, Bid, Reconciler, Rules, Server, Store}
      alias AuctionHouse.Repo
      alias AuctionHouse.TestClock

      @moduletag :capture_log
    end
  end

  setup_all do
    config = Application.fetch_env!(:auction_house, Repo)

    restart_repo(
      Keyword.merge(config,
        pool: DBConnection.ConnectionPool,
        pool_size: 20,
        # Reconnects quickly after the simulated outage.
        backoff_min: 50,
        backoff_max: 200
      )
    )

    on_exit(fn ->
      restart_repo(config)
      Sandbox.mode(Repo, :manual)
    end)
  end

  setup do
    TestClock.set(@start)

    on_exit(fn ->
      stop_auctions()
      Repo.query!("TRUNCATE users, users_tokens, auctions, bids")
      TestClock.reset()
    end)
  end

  defp restart_repo(config) do
    :ok = Supervisor.terminate_child(AuctionHouse.Supervisor, Repo)
    Application.put_env(:auction_house, Repo, config)
    {:ok, _pid} = Supervisor.restart_child(AuctionHouse.Supervisor, Repo)
  end

  @doc "Stops every auction process, as a shutdown would."
  def stop_auctions do
    for {_id, pid, _type, _modules} <- DynamicSupervisor.which_children(@dynamic_supervisor),
        is_pid(pid),
        do: DynamicSupervisor.terminate_child(@dynamic_supervisor, pid)
  end

  @doc "The time at which every test starts, moved by an amount."
  def at(amount, unit \\ :second), do: DateTime.add(@start, amount, unit)

  @doc "Creates `count` users and returns their scopes."
  def scopes(count) do
    now = DateTime.utc_now(:second)

    rows =
      for _ <- 1..count do
        id = Ecto.UUID.generate()
        %{id: id, email: "#{id}@example.com", inserted_at: now, updated_at: now}
      end

    {^count, users} = Repo.insert_all(User, rows, returning: true)
    Enum.map(users, &Scope.for_user/1)
  end

  @doc "Publishes an auction by a new seller. Its process is running and loaded."
  def live_auction(attrs \\ %{}) do
    [seller] = scopes(1)

    attrs =
      Enum.into(attrs, %{
        title: "Vintage camera",
        start_price: 1_000,
        increment: 100,
        duration_seconds: 3_600
      })

    {:ok, draft} = Auctions.create_auction(seller, attrs)
    {:ok, auction} = Auctions.publish_auction(seller, draft.id)
    server!(auction)
    %{auction: auction, seller: seller}
  end

  def bid(scope, auction, amount, request_id \\ Ecto.UUID.generate()),
    do: Auctions.place_bid(scope, auction.id, amount, request_id)

  @doc """
  Retries an unknown outcome with the same request, as clients should, for up to 15
  seconds.
  """
  def bid_until_known(scope, auction, amount, request_id \\ Ecto.UUID.generate()) do
    wait_until(fn ->
      case bid(scope, auction, amount, request_id) do
        {:error, reason} when reason in [:unknown_outcome, :temporarily_unavailable] -> nil
        result -> result
      end
    end)
  end

  @doc """
  Bids up to `tries` times: first `amount`, then the minimum named in a rejection or
  the next minimum after a success. Returns all results.
  """
  def bid_repeatedly(_scope, _auction, _amount, 0), do: []

  def bid_repeatedly(scope, auction, amount, tries) do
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

  @doc "Repeats `fun` until it returns a truthy value, and returns that. Fails after `limit` ms."
  def wait_until(fun, limit \\ 15_000) do
    poll(fun, System.monotonic_time(:millisecond) + limit)
  end

  defp poll(fun, deadline) do
    result = fun.()

    cond do
      result ->
        result

      System.monotonic_time(:millisecond) > deadline ->
        flunk("the condition was not met in time")

      true ->
        Process.sleep(5)
        poll(fun, deadline)
    end
  end

  @doc "Runs each function in its own process, all released at the same moment."
  def run_together(functions) do
    tasks =
      for function <- functions do
        Task.async(fn ->
          receive do: (:go -> function.())
        end)
      end

    Enum.each(tasks, &send(&1.pid, :go))
    Task.await_many(tasks, 45_000)
  end

  @doc "The auction process, once it has loaded."
  def server!(auction) do
    pid = Server.whereis(auction.id)
    assert is_pid(pid)
    # Answered only after loading. Moving the clock earlier would trigger recovery.
    :sys.get_state(pid)
    pid
  end

  def timer_ref(pid), do: :sys.get_state(pid).timer_ref

  @doc "Sends the end-of-auction message, as the current timer would."
  def fire_timer(pid), do: send(pid, {:end_timer, timer_ref(pid)})

  @doc "Moves the clock to the end and waits for the process to close the auction."
  def close(auction) do
    pid = server!(auction)
    ref = Process.monitor(pid)
    TestClock.set(:sys.get_state(pid).auction.ends_at)
    fire_timer(pid)
    assert_receive {:DOWN, ^ref, :process, ^pid, :normal}, 5_000
  end

  def reload(auction), do: Repo.get!(Auction, auction.id)

  @doc """
  Checks all six invariants against the database. `accepted` holds every bid that
  was reported as successful.
  """
  def assert_stored(auction, accepted) do
    import Ecto.Query

    auction = reload(auction)
    bids = Repo.all(from b in Bid, where: b.auction_id == ^auction.id)
    assert_invariants(auction, bids)

    stored = Enum.frequencies_by(bids, &{&1.bidder_id, &1.request_id, &1.amount})

    for bid <- accepted do
      assert stored[{bid.bidder_id, bid.request_id, bid.amount}] == 1,
             "5: a successful bid is not stored exactly once"
    end

    if auction.status == :closed do
      for bid <- bids do
        assert bid.auction_version < auction.version, "6: bid stored after closing"
        assert DateTime.before?(bid.inserted_at, auction.closed_at), "6: bid after the end"
      end
    end

    {auction, bids}
  end
end
