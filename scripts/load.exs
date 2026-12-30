# Load test: many simulated bidders calling `Auctions.place_bid` directly.
#
#     export MIX_ENV=prod SECRET_KEY_BASE=$(mix phx.gen.secret) \
#       DATABASE_URL=ecto://postgres:postgres@localhost/auction_house_load
#     mix do ecto.create + ecto.migrate + run scripts/load.exs
#
# Options, after the file name: --auctions 1000 --bidders 5000 --seconds 60
# --interval 1000 (average milliseconds between two bids of one bidder).
#
# It EMPTIES the database, so the name of the database must end in `_load`.

defmodule Load.Histogram do
  # Counts in buckets that are 2% wide, so percentiles are accurate to about 2%.
  @base :math.log(1.02)
  @buckets 1_200

  def new, do: :counters.new(@buckets, [:write_concurrency])

  def add(histogram, microseconds) do
    bucket = microseconds |> max(1) |> :math.log() |> Kernel./(@base) |> trunc()
    :counters.add(histogram, min(bucket + 1, @buckets), 1)
  end

  def percentiles(histogram, wanted) do
    counts = for i <- 1..@buckets, do: :counters.get(histogram, i)
    total = Enum.sum(counts)
    Enum.map(wanted, &{&1, value(counts, max(ceil(total * &1 / 100), 1), 0)})
  end

  defp value([], _rank, _bucket), do: 0.0
  defp value([n | _], rank, bucket) when n >= rank, do: :math.pow(1.02, bucket + 0.5) / 1_000
  defp value([n | rest], rank, bucket), do: value(rest, rank - n, bucket + 1)
end

defmodule Load do
  import Ecto.Query

  alias AuctionHouse.Accounts.{Scope, User}
  alias AuctionHouse.Auctions
  alias AuctionHouse.Auctions.{Auction, Bid, Server}
  alias AuctionHouse.Repo
  alias Load.Histogram

  @defaults [auctions: 1_000, bidders: 5_000, seconds: 60, interval: 1_000]

  def run(argv) do
    {options, []} = OptionParser.parse!(argv, strict: for({key, _} <- @defaults, do: {key, :integer}))
    options = Map.new(Keyword.merge(@defaults, options))
    check_database()
    # The log line for each bid would mostly measure the console.
    Logger.configure(level: :warning)

    Repo.query!("TRUNCATE users, users_tokens, auctions, bids")
    auctions = publish(options)
    bidders = users(options.bidders)
    pids = Map.new(auctions, &{&1.id, server(&1.id)})
    monitors = for {_id, pid} <- pids, do: Process.monitor(pid)
    prices = track_prices(auctions)
    metrics = attach_metrics()

    IO.puts("running #{inspect(options)}")
    :erlang.system_flag(:scheduler_wall_time, true)
    before = :scheduler.sample()
    outcomes = bid(bidders, auctions, prices, metrics, options)
    usage = :scheduler.utilization(before, :scheduler.sample())

    crashes = Enum.count(monitors, &down?/1)
    report(outcomes, metrics, usage, options)
    report_memory(pids)
    IO.puts("server crashes: #{crashes}")

    await_closed(System.monotonic_time(:second) + 120)
    check(outcomes)
    if crashes > 0, do: raise("#{crashes} auction processes crashed")
  end

  defp check_database do
    name = Repo.query!("SELECT current_database()").rows |> hd() |> hd()
    if !String.ends_with?(name, "_load"), do: raise("refusing to empty #{name}")
  end

  defp users(count) do
    now = DateTime.utc_now(:second)

    1..count
    |> Enum.map(fn _ ->
      id = Ecto.UUID.generate()
      %{id: id, email: "#{id}@example.com", inserted_at: now, updated_at: now}
    end)
    |> Enum.chunk_every(1_000)
    |> Enum.flat_map(fn rows ->
      Repo.insert_all(User, rows)
      Enum.map(rows, &Scope.for_user(%User{id: &1.id}))
    end)
  end

  # Auctions last until after the bidding, with more than 30 seconds to spare, so that
  # they also close under test.
  defp publish(options) do
    attrs = %{
      title: "Load test",
      start_price: 1_000,
      increment: 100,
      duration_seconds: max(options.seconds + 45, 60)
    }

    sellers = users(ceil(options.auctions / 20))

    1..options.auctions
    |> Enum.zip(Stream.cycle(sellers))
    |> Task.async_stream(
      fn {_, seller} ->
        {:ok, draft} = Auctions.create_auction(seller, attrs)
        {:ok, auction} = Auctions.publish_auction(seller, draft.id)
        auction
      end,
      max_concurrency: 8,
      timeout: 60_000
    )
    |> Enum.map(fn {:ok, auction} -> auction end)
  end

  defp server(id) do
    pid = Server.whereis(id)
    # Answered once it has loaded.
    :sys.get_state(pid)
    pid
  end

  # Bidders see prices as a page would: from broadcasts, slightly late.
  defp track_prices(auctions) do
    table = :ets.new(:prices, [:public, read_concurrency: true])
    for auction <- auctions, do: :ets.insert(table, {auction.id, Auctions.minimum_bid(auction)})
    parent = self()

    spawn_link(fn ->
      :ok = Auctions.subscribe_list()
      send(parent, :subscribed)
      follow(table)
    end)

    receive do: (:subscribed -> table)
  end

  defp follow(table) do
    receive do
      {:auction_listed, _event, snapshot} ->
        :ets.insert(table, {snapshot.auction_id, snapshot.minimum_bid})
    end

    follow(table)
  end

  defp attach_metrics do
    metrics = Map.new([:accepted, :rejected, :queue, :commit], &{&1, Histogram.new()})
    :telemetry.attach("load", [:auction_house, :repo, :query], &__MODULE__.query/4, metrics)
    metrics
  end

  def query(_event, measurements, metadata, metrics) do
    # Only checking out a connection has a queue time.
    if time = measurements[:queue_time], do: Histogram.add(metrics.queue, microseconds(time))

    if String.downcase(to_string(metadata.query)) == "commit",
      do: Histogram.add(metrics.commit, microseconds(measurements[:query_time] || 0))
  end

  defp bid(bidders, auctions, prices, metrics, options) do
    ids = auctions |> Enum.map(& &1.id) |> List.to_tuple()
    deadline = now_ms() + options.seconds * 1_000
    context = %{ids: ids, prices: prices, metrics: metrics, deadline: deadline, options: options}

    bidders
    |> Enum.map(&Task.async(fn -> bid_loop(&1, context, {%{}, []}) end))
    |> Task.await_many(:infinity)
    |> Enum.reduce(%{counts: %{}, accepted: []}, fn {counts, accepted}, total ->
      %{
        counts: Map.merge(total.counts, counts, fn _reason, a, b -> a + b end),
        accepted: accepted ++ total.accepted
      }
    end)
  end

  defp bid_loop(scope, context, {counts, accepted} = result) do
    # Evenly spread around the average.
    Process.sleep(:rand.uniform(2 * context.options.interval))

    if now_ms() < context.deadline do
      id = elem(context.ids, :rand.uniform(tuple_size(context.ids)) - 1)
      [{_, amount}] = :ets.lookup(context.prices, id)
      {outcome, results} = place(scope, id, amount, Ecto.UUID.generate(), context, [])
      counts = Enum.reduce(results, counts, &Map.update(&2, &1, 1, fn n -> n + 1 end))
      accepted = if match?({:ok, _}, outcome), do: [elem(outcome, 1) | accepted], else: accepted
      bid_loop(scope, context, {counts, accepted})
    else
      result
    end
  end

  # An unknown outcome is retried with the same request ID, as clients should.
  defp place(scope, id, amount, request_id, context, results) do
    started = System.monotonic_time()
    outcome = Auctions.place_bid(scope, id, amount, request_id)
    time = microseconds(System.monotonic_time() - started)
    kind = if match?({:ok, _}, outcome), do: :accepted, else: :rejected
    Histogram.add(context.metrics[kind], time)
    results = [name(outcome) | results]

    if outcome in [{:error, :unknown_outcome}, {:error, :temporarily_unavailable}] do
      Process.sleep(500)
      place(scope, id, amount, request_id, context, results)
    else
      {outcome, results}
    end
  end

  defp name({:ok, _bid}), do: :accepted
  defp name({:error, {:too_low, _minimum}}), do: :too_low
  defp name({:error, reason}), do: reason

  defp report(%{counts: counts}, metrics, usage, options) do
    IO.puts("schedulers: #{System.schedulers_online()}, pool size: #{Repo.config()[:pool_size]}")

    for {reason, count} <- Enum.sort_by(counts, &(-elem(&1, 1))),
        do: IO.puts("#{reason}: #{count} (#{Float.round(count / options.seconds, 1)}/s)")

    for {name, histogram} <- metrics do
      values = for {p, ms} <- Histogram.percentiles(histogram, [50, 99, 100]), do: "p#{p}=#{ms(ms)}"
      IO.puts("#{name} latency in ms: #{Enum.join(values, " ")}")
    end

    {:total, _share, percent} = List.keyfind(usage, :total, 0)
    IO.puts("scheduler use of the Erlang VM: #{percent}")
  end

  defp report_memory(pids) do
    for {name, find} <- [
          server: &Server.whereis/1,
          supervisor: &AuctionHouse.Auctions.Registry.whereis(:supervisor, &1)
        ] do
      sizes = for {id, _} <- pids, pid = find.(id), do: elem(Process.info(pid, :memory), 1)
      average = Float.round(Enum.sum(sizes) / length(sizes) / 1024, 1)
      IO.puts("memory per #{name}: average #{average} KiB, max #{Float.round(Enum.max(sizes) / 1024, 1)} KiB")
    end
  end

  defp down?(ref) do
    receive do
      {:DOWN, ^ref, :process, _pid, _reason} -> true
    after
      0 -> false
    end
  end

  defp await_closed(limit) do
    live = Repo.aggregate(from(a in Auction, where: a.status == :live), :count)

    cond do
      live == 0 ->
        :ok

      System.monotonic_time(:second) > limit ->
        raise "#{live} auctions did not close"

      true ->
        Process.sleep(500)
        await_closed(limit)
    end
  end

  # All six invariants, for every auction.
  defp check(%{accepted: accepted}) do
    bids = Bid |> Repo.all(timeout: 60_000) |> Enum.group_by(& &1.auction_id)
    auctions = Repo.all(Auction)

    for auction <- auctions do
      own = Map.get(bids, auction.id, [])
      AuctionHouse.AuctionInvariants.assert_invariants(auction, own)

      for bid <- own do
        true = bid.auction_version < auction.version
        true = DateTime.before?(bid.inserted_at, auction.closed_at)
      end
    end

    key = &{&1.auction_id, &1.bidder_id, &1.request_id, &1.amount}
    stored = bids |> Map.values() |> List.flatten() |> Enum.map(key)
    # Each request of this test was answered in the end, so both must be the same.
    true = Enum.sort(stored) == accepted |> Enum.map(key) |> Enum.sort()
    IO.puts("all invariants hold for #{length(auctions)} closed auctions with #{length(stored)} bids")
  end

  defp microseconds(native), do: System.convert_time_unit(native, :native, :microsecond)
  defp now_ms, do: System.monotonic_time(:millisecond)
  defp ms(value), do: Float.round(value, 2)
end

Mix.ensure_application!(:ex_unit)
Code.require_file("../test/support/auction_invariants.ex", __DIR__)
Load.run(System.argv())
