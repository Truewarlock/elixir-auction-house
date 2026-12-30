defmodule AuctionHouse.Auctions do
  @moduledoc """
  The public API for auctions. The web layer calls only this module.

  Users are always taken from the authenticated scope.
  """

  require Logger

  alias AuctionHouse.Accounts.{Scope, User}
  alias AuctionHouse.Auctions.{Auction, AuctionSupervisor, Bid, Events, Rules, Server, Store}
  alias AuctionHouse.Clock

  @database_errors [DBConnection.ConnectionError, Postgrex.Error]

  @type error :: {:error, Rules.bid_error() | atom()}

  defdelegate subscribe(auction_id), to: Events
  defdelegate subscribe_list(), to: Events

  @spec create_auction(Scope.t(), map()) :: {:ok, Auction.t()} | {:error, Ecto.Changeset.t()}
  def create_auction(%Scope{user: %User{id: user_id}}, attrs),
    do: Store.insert_draft(user_id, attrs)

  @spec update_auction(Scope.t(), String.t(), map()) ::
          {:ok, Auction.t()} | {:error, Ecto.Changeset.t() | atom()}
  def update_auction(%Scope{user: %User{id: user_id}}, auction_id, attrs) do
    with {:ok, auction_id} <- cast_id(auction_id, :not_found),
         do: Store.update_draft(auction_id, user_id, attrs)
  end

  @spec publish_auction(Scope.t(), String.t()) :: {:ok, Auction.t()} | error()
  def publish_auction(%Scope{user: %User{id: user_id}}, auction_id) do
    with {:ok, auction_id} <- cast_id(auction_id, :not_found),
         {:ok, auction} <-
           Store.transition(auction_id, &Rules.publish(&1, user_id, Clock.now())) do
      # If this fails, the reconciler starts the process.
      _ = AuctionSupervisor.start(auction_id)
      Events.announce(auction, :published)
      {:ok, auction}
    end
  end

  @doc "Cancels a draft directly, or a live auction through its process."
  @spec cancel_auction(Scope.t(), String.t()) :: :ok | error()
  def cancel_auction(%Scope{user: %User{id: user_id}}, auction_id) do
    with {:ok, auction_id} <- cast_id(auction_id, :not_found) do
      case Store.transition(auction_id, &cancel_draft(&1, user_id)) do
        {:ok, _auction} -> :ok
        {:error, :not_draft} -> cancel_live(auction_id, user_id)
        {:error, reason} -> {:error, reason}
      end
    end
  end

  defp cancel_draft(auction, user_id) do
    with :ok <- Rules.check_edit(auction, user_id),
         do: Rules.cancel(auction, user_id, Clock.now())
  end

  defp cancel_live(auction_id, user_id) do
    case call_server(auction_id, {:cancel, user_id}) do
      {:reply, reply} -> reply
      :not_live -> {:error, :auction_ended}
      {:error, reason} -> {:error, reason}
    end
  end

  @doc """
  Places a bid of `amount` cents.

  `request_id` is a UUID identifying this attempt. After `:unknown_outcome` or
  `:temporarily_unavailable`, retry with the same one: a stored bid is returned
  instead of being placed twice. A new attempt needs a new one.
  """
  @spec place_bid(Scope.t(), String.t(), term(), String.t()) :: {:ok, Bid.t()} | error()
  def place_bid(%Scope{user: %User{id: user_id}}, auction_id, amount, request_id) do
    with {:ok, auction_id} <- cast_id(auction_id, :not_found),
         {:ok, request_id} <- cast_id(request_id, :invalid_request) do
      started = System.monotonic_time()
      attempt = %{bidder_id: user_id, amount: amount, request_id: request_id}
      result = submit(auction_id, attempt)
      log_bid(auction_id, result, System.monotonic_time() - started)
      result
    end
  end

  defp submit(auction_id, attempt) do
    case call_server(auction_id, {:bid, attempt}) do
      {:reply, {:ok, bid}} -> {:ok, bid}
      {:reply, {:error, reason}} -> original_result(auction_id, attempt, reason)
      :not_live -> original_result(auction_id, attempt, :auction_ended)
      {:error, reason} -> {:error, reason}
    end
  end

  # A rejected request may be a retry of a stored bid, whose result takes priority.
  # Checking here, not in the server, keeps rejections from queueing for the database.
  defp original_result(auction_id, attempt, reason) do
    case Store.get_bid(auction_id, attempt.bidder_id, attempt.request_id) do
      nil ->
        {:error, reason}

      existing ->
        with {:duplicate, bid} <- Rules.check_bid(%{}, attempt, existing, Clock.now()),
             do: {:ok, bid}
    end
  rescue
    _error in @database_errors -> {:error, :unknown_outcome}
  end

  # Calls the auction's process. If there is none, starts it and tries once more.
  defp call_server(auction_id, request) do
    with :no_process <- try_call(Server.whereis(auction_id), request) do
      case Store.get_auction(auction_id) do
        nil -> {:error, :not_found}
        %{status: :live} -> start_and_call(auction_id, request)
        _not_live -> :not_live
      end
    end
  rescue
    _error in @database_errors -> {:error, :temporarily_unavailable}
  end

  defp start_and_call(auction_id, request) do
    with {:ok, pid} <- AuctionSupervisor.ensure_server(auction_id),
         result when result != :no_process <- try_call(pid, request) do
      result
    else
      _no_process -> {:error, :temporarily_unavailable}
    end
  end

  defp try_call(nil, _request), do: :no_process

  defp try_call(pid, request) do
    case Server.call(pid, request) do
      {:error, :stale} ->
        await_exit(pid)
        :no_process

      reply ->
        {:reply, reply}
    end
  catch
    :exit, {:noproc, _call} -> :no_process
    :exit, _timeout_or_crash -> {:error, :unknown_outcome}
  end

  defp await_exit(pid) do
    ref = Process.monitor(pid)

    receive do
      {:DOWN, ^ref, :process, ^pid, _reason} -> :ok
    after
      1_000 -> Process.demonitor(ref, [:flush])
    end
  end

  defp cast_id(id, error) do
    case Ecto.UUID.cast(id) do
      {:ok, id} -> {:ok, id}
      :error -> {:error, error}
    end
  end

  defp log_bid(auction_id, result, duration) do
    Logger.info(fn ->
      outcome = with {:ok, _bid} <- result, do: :accepted
      ms = System.convert_time_unit(duration, :native, :microsecond) / 1_000
      "auction=#{auction_id} bid=#{inspect(outcome)} duration_ms=#{ms}"
    end)
  end
end
