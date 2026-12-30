defmodule AuctionHouse.Auctions do
  @moduledoc """
  The public API for auctions. The web layer calls only this module.

  Users are always taken from the authenticated scope.
  """

  require Logger

  alias AuctionHouse.Accounts.{Scope, User}

  alias AuctionHouse.Auctions.{
    Auction,
    AuctionSupervisor,
    Bid,
    Events,
    RateLimiter,
    Rules,
    Server,
    Store
  }

  alias AuctionHouse.Clock

  @database_errors [DBConnection.ConnectionError, Postgrex.Error]

  @per_page 24
  @shown_bids 20
  @max_live_auctions 20

  @type error :: {:error, Rules.bid_error() | atom()}

  defdelegate minimum_bid(auction), to: Rules
  defdelegate standing(auction, user_id), to: Rules
  defdelegate subscribe_list(), to: Events

  @doc "Subscribes to an auction. Do this before loading it, or an update may be missed."
  def subscribe(auction_id) do
    with {:ok, auction_id} <- cast_id(auction_id, :not_found), do: Events.subscribe(auction_id)
  end

  @doc "A page of live auctions, ending soonest first."
  def list_live_auctions(page), do: Store.list_live(page, @per_page)

  @doc "The user's own auctions, newest first."
  def list_my_auctions(%Scope{user: %User{id: user_id}}), do: Store.list_by_seller(user_id)

  @doc """
  The auctions the user has bid on, with their highest bid and standing: live ones
  first, ending soonest first, then closed ones, latest first.
  """
  def list_my_bids(%Scope{user: %User{id: user_id}}) do
    {live, closed} =
      user_id
      |> Store.list_by_bidder()
      |> Enum.map(fn {auction, amount} ->
        %{auction: auction, amount: amount, standing: Rules.standing(auction, user_id)}
      end)
      |> Enum.split_with(&(&1.auction.status == :live))

    Enum.reverse(live) ++ closed
  end

  @doc """
  Loads what the auction page shows: the auction, its newest bids and all bidder IDs
  in order of first bid. Unpublished auctions are only found by their seller.

  The IDs are for numbering bidders and must never be sent to the browser.
  """
  @spec get_auction_page(Scope.t() | nil, String.t()) ::
          {:ok, %{auction: Auction.t(), bids: [Bid.t()], bidder_ids: [Ecto.UUID.t()]}}
          | {:error, :not_found}
  def get_auction_page(scope, auction_id) do
    with {:ok, auction_id} <- cast_id(auction_id, :not_found),
         %Auction{} = auction <- Store.get_auction(auction_id),
         true <- published?(auction) or seller?(scope, auction) do
      {:ok,
       %{
         auction: auction,
         bids: Store.list_bids(auction, @shown_bids),
         bidder_ids: Store.list_bidder_ids(auction)
       }}
    else
      _not_visible -> {:error, :not_found}
    end
  end

  @doc "Loads the user's own draft for editing."
  @spec get_draft(Scope.t(), String.t()) :: {:ok, Auction.t()} | {:error, :not_found | :not_draft}
  def get_draft(scope, auction_id) do
    with {:ok, %{auction: auction}} <- get_auction_page(scope, auction_id) do
      cond do
        not seller?(scope, auction) -> {:error, :not_found}
        auction.status != :draft -> {:error, :not_draft}
        true -> {:ok, auction}
      end
    end
  end

  # Only published auctions have an end, including those cancelled later.
  defp published?(auction), do: auction.ends_at != nil

  @doc "Whether the scope's user is the seller."
  def seller?(%Scope{user: %User{id: user_id}}, %{seller_id: user_id}), do: true
  def seller?(_scope, _auction), do: false

  @doc "A changeset for showing and checking the auction form."
  def change_auction(auction \\ %Auction{}, attrs), do: Auction.draft_changeset(auction, attrs)

  @spec create_auction(Scope.t(), map()) :: {:ok, Auction.t()} | {:error, Ecto.Changeset.t()}
  def create_auction(%Scope{user: %User{id: user_id}}, attrs),
    do: Store.insert_draft(user_id, attrs)

  @spec update_auction(Scope.t(), String.t(), map()) ::
          {:ok, Auction.t()} | {:error, Ecto.Changeset.t() | atom()}
  def update_auction(%Scope{user: %User{id: user_id}}, auction_id, attrs) do
    with {:ok, auction_id} <- cast_id(auction_id, :not_found),
         do: Store.update_draft(auction_id, user_id, attrs)
  end

  @doc "Publishes a draft. A user can have up to 20 live auctions."
  @spec publish_auction(Scope.t(), String.t()) :: {:ok, Auction.t()} | error()
  def publish_auction(%Scope{user: %User{id: user_id}}, auction_id) do
    with {:ok, auction_id} <- cast_id(auction_id, :not_found),
         {:ok, auction} <-
           Store.publish(auction_id, user_id, @max_live_auctions, Clock.now()) do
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

  `:rate_limited` says nothing about earlier attempts with the same `request_id`.
  """
  @spec place_bid(Scope.t(), String.t(), term(), String.t()) :: {:ok, Bid.t()} | error()
  def place_bid(%Scope{user: %User{id: user_id}}, auction_id, amount, request_id) do
    with {:ok, auction_id} <- cast_id(auction_id, :not_found),
         {:ok, request_id} <- cast_id(request_id, :invalid_request) do
      started = System.monotonic_time()
      attempt = %{bidder_id: user_id, amount: amount, request_id: request_id}

      result =
        if RateLimiter.allow?(user_id, Clock.now()),
          do: submit(auction_id, attempt),
          else: {:error, :rate_limited}

      log_bid(auction_id, result, System.monotonic_time() - started)
      result
    end
  end

  # For the "Crash this auction" button. Does not exist outside development.
  if Application.compile_env(:auction_house, :crash_button, false) do
    @doc "Kills the auction's process."
    def crash_auction(auction_id) do
      pid = Server.whereis(auction_id)
      if pid, do: Process.exit(pid, :kill)
      :ok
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
