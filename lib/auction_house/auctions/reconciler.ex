defmodule AuctionHouse.Auctions.Reconciler do
  @moduledoc """
  Starts missing auction processes, at startup and every five seconds.
  """

  use GenServer

  require Logger

  alias AuctionHouse.Auctions.{AuctionSupervisor, Server, Store}

  @interval 5_000

  def start_link(opts \\ []), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @impl true
  def init(opts) do
    {:ok, %{interval: Keyword.get(opts, :interval, @interval)}, {:continue, :reconcile}}
  end

  @impl true
  def handle_continue(:reconcile, state), do: reconcile(state)

  @impl true
  def handle_info(:reconcile, state), do: reconcile(state)

  defp reconcile(state) do
    start_missing()
    Process.send_after(self(), :reconcile, state.interval)
    {:noreply, state}
  end

  # Any failure, such as an unavailable database, waits for the next round.
  # Crashing instead could use up the restart limit of the whole application.
  defp start_missing do
    for id <- Store.live_auction_ids(), Server.whereis(id) == nil do
      with {:error, reason} <- AuctionSupervisor.start(id) do
        Logger.error("auction=#{id} could not start: #{inspect(reason)}")
      end
    end
  rescue
    error -> Logger.error("reconciler will retry: #{Exception.message(error)}")
  catch
    :exit, reason -> Logger.error("reconciler will retry: #{inspect(reason)}")
  end
end
