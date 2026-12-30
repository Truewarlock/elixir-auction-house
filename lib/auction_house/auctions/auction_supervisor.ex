defmodule AuctionHouse.Auctions.AuctionSupervisor do
  @moduledoc """
  Supervises the process of one auction.

  Restart limits cover all children of a supervisor together. With one supervisor
  per auction, an auction that keeps crashing only uses up its own limit. Then this
  supervisor gives up, and the reconciler starts a new one later.
  """

  use Supervisor, restart: :temporary

  alias AuctionHouse.Auctions.{Registry, Server}

  @dynamic_supervisor AuctionHouse.Auctions.DynamicSupervisor
  @restart_checks 50
  @restart_check_ms 10

  def start_link(auction_id) do
    Supervisor.start_link(__MODULE__, auction_id, name: Registry.via(:supervisor, auction_id))
  end

  @impl true
  def init(auction_id) do
    Supervisor.init([{Server, auction_id}],
      strategy: :one_for_one,
      max_restarts: 3,
      max_seconds: 10,
      auto_shutdown: :any_significant
    )
  end

  @doc """
  Returns the auction's process, starting it if needed. If it is just being
  restarted, waits up to half a second for the new one.
  """
  @spec ensure_server(Ecto.UUID.t()) :: {:ok, pid()} | {:error, term()}
  def ensure_server(auction_id) do
    case start(auction_id) do
      {:ok, supervisor} -> await_server(supervisor, @restart_checks)
      {:error, reason} -> {:error, reason}
    end
  end

  @doc "Starts the auction's supervisor. An existing one is not an error."
  @spec start(Ecto.UUID.t()) :: {:ok, pid()} | {:error, term()}
  def start(auction_id) do
    case DynamicSupervisor.start_child(@dynamic_supervisor, {__MODULE__, auction_id}) do
      {:ok, supervisor} -> {:ok, supervisor}
      {:error, {:already_started, supervisor}} -> {:ok, supervisor}
      {:error, reason} -> {:error, reason}
    end
  end

  defp await_server(_supervisor, 0), do: {:error, :restarting}

  defp await_server(supervisor, checks) do
    with [{_id, pid, _type, _modules}] when is_pid(pid) <- Supervisor.which_children(supervisor),
         true <- Process.alive?(pid) do
      {:ok, pid}
    else
      # The supervisor has not handled the exit yet.
      _restarting ->
        Process.sleep(@restart_check_ms)
        await_server(supervisor, checks - 1)
    end
  catch
    :exit, reason -> {:error, reason}
  end
end
