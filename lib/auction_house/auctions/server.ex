defmodule AuctionHouse.Auctions.Server do
  @moduledoc """
  One process per live auction: a fast, ordered gatekeeper for its changes.

  The database is the source of truth. Every change is committed, then applied to
  the state, then announced, then answered. After an unexpected database error the
  process crashes and reloads, because it cannot know whether the commit happened.
  """

  use GenServer, restart: :transient, significant: true

  alias AuctionHouse.Auctions.{Events, Registry, Rules, Store}
  alias AuctionHouse.Clock

  @call_timeout 5_000
  @fields [
    :id,
    :seller_id,
    :status,
    :start_price,
    :increment,
    :current_price,
    :leader_id,
    :bid_count,
    :ends_at,
    :version
  ]

  # Lets recovery tests kill the process at exact points. Elsewhere these calls
  # compile to nothing.
  if Application.compile_env(:auction_house, :kill_points, false) do
    defp kill_point(point, state), do: AuctionHouse.KillPoints.reach(point, state.auction.id)
  else
    defmacrop kill_point(_point, _state), do: :ok
  end

  def start_link(auction_id) do
    GenServer.start_link(__MODULE__, auction_id, name: Registry.via(:server, auction_id))
  end

  @doc "The auction's process, or `nil`."
  def whereis(auction_id), do: Registry.whereis(:server, auction_id)

  @doc """
  Sends a request to the process. Exits like `GenServer.call/3`, and may return
  `{:error, :stale}`, which means nothing was saved and the process is reloading.
  """
  def call(pid, request), do: GenServer.call(pid, request, @call_timeout)

  @impl true
  def init(auction_id) do
    state = %{auction: nil, timer: nil, timer_ref: nil, clock: Clock.impl()}
    {:ok, state, {:continue, {:load, auction_id}}}
  end

  @impl true
  def handle_continue({:load, auction_id}, state) do
    case Store.get_auction(auction_id) do
      %{status: :live} = auction ->
        recover(%{state | auction: Map.take(auction, @fields)})

      auction ->
        if auction, do: Events.announce(auction, :loaded)
        {:stop, :normal, state}
    end
  end

  @impl true
  def handle_call({:bid, attempt}, _from, state) do
    now = state.clock.now()

    # A repeated request is recognised when saving, or by the caller after an error.
    case Rules.check_bid(state.auction, attempt, nil, now) do
      {:ok, changes} -> save_bid(state, attempt, changes, now)
      {:error, reason} -> {:reply, {:error, reason}, state}
    end
  end

  def handle_call({:cancel, user_id}, _from, state) do
    with {:ok, changes} <- Rules.cancel(state.auction, user_id, state.clock.now()),
         :ok <- Store.save(state.auction, changes) do
      state = apply_changes(state, changes)
      Events.announce(state.auction, :cancelled)
      {:stop, :normal, :ok, state}
    else
      {:error, :stale} -> {:stop, :stale, {:error, :stale}, state}
      {:error, reason} -> {:reply, {:error, reason}, state}
    end
  end

  @impl true
  def handle_info({:end_timer, ref}, %{timer_ref: ref} = state) do
    with {:ok, changes} <- Rules.close(state.auction, state.clock.now()),
         :ok <- Store.save(state.auction, changes) do
      kill_point(:after_commit, state)
      state = apply_changes(state, changes)
      Events.announce(state.auction, :closed)
      {:stop, :normal, state}
    else
      {:error, :not_due} -> {:noreply, start_timer(state)}
      {:error, :stale} -> {:stop, :stale, state}
    end
  end

  # A cancelled timer may already have sent its message.
  def handle_info({:end_timer, _old_ref}, state), do: {:noreply, state}

  defp recover(state) do
    case Rules.recover(state.auction, state.clock.now()) do
      :unchanged ->
        Events.announce(state.auction, :loaded)
        {:noreply, start_timer(state)}

      {:ok, changes} ->
        case Store.save(state.auction, changes) do
          :ok ->
            state = apply_changes(state, changes)
            Events.announce(state.auction, :loaded)
            {:noreply, state}

          {:error, :stale} ->
            {:stop, :stale, state}
        end
    end
  end

  defp save_bid(state, attempt, changes, now) do
    kill_point(:before_transaction, state)

    case Store.save_bid(state.auction, attempt, changes, now) do
      {:ok, bid} ->
        kill_point(:after_commit, state)
        state = apply_changes(state, changes)
        Events.announce(state.auction, :price_changed, bid)
        kill_point(:after_broadcast, state)
        {:reply, {:ok, bid}, state}

      {:duplicate, bid} ->
        {:reply, {:ok, bid}, state}

      {:error, :request_conflict} ->
        {:reply, {:error, :request_conflict}, state}

      {:error, :stale} ->
        {:stop, :stale, {:error, :stale}, state}
    end
  end

  defp apply_changes(state, changes) do
    auction = Map.merge(state.auction, Map.take(changes, @fields))
    changed_end? = auction.ends_at != state.auction.ends_at
    state = %{state | auction: auction}
    if changed_end?, do: start_timer(state), else: state
  end

  # Each timer has its own reference, so messages from older ones can be ignored.
  defp start_timer(state) do
    if state.timer, do: Process.cancel_timer(state.timer)
    left = DateTime.diff(state.auction.ends_at, state.clock.now(), :microsecond)
    # Rounded up, so that the timer does not fire just before the end.
    delay = max(div(left + 999, 1_000), 0)
    ref = make_ref()
    %{state | timer: Process.send_after(self(), {:end_timer, ref}, delay), timer_ref: ref}
  end
end
