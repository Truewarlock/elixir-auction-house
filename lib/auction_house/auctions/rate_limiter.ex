defmodule AuctionHouse.Auctions.RateLimiter do
  @moduledoc """
  Counts each user's bid attempts per second of the clock, across all their tabs.
  """

  use GenServer

  @cleanup_ms 10_000

  def start_link(_opts), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @doc "Counts one attempt, and returns whether the user may make it."
  @spec allow?(Ecto.UUID.t(), DateTime.t()) :: boolean()
  def allow?(user_id, now) do
    key = {user_id, DateTime.to_unix(now)}
    # `:infinity` is greater than any number.
    :ets.update_counter(__MODULE__, key, 1, {key, 0}) <= limit()
  end

  defp limit, do: Application.get_env(:auction_house, :bids_per_second, 5)

  @impl true
  def init(nil) do
    :ets.new(__MODULE__, [:named_table, :public, write_concurrency: true])
    schedule_cleanup()
    {:ok, nil}
  end

  @impl true
  def handle_info(:cleanup, state) do
    current = DateTime.to_unix(AuctionHouse.Clock.now())
    :ets.select_delete(__MODULE__, [{{{:_, :"$1"}, :_}, [{:<, :"$1", current}], [true]}])
    schedule_cleanup()
    {:noreply, state}
  end

  defp schedule_cleanup, do: Process.send_after(self(), :cleanup, @cleanup_ms)
end
