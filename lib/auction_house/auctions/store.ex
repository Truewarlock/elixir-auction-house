defmodule AuctionHouse.Auctions.Store do
  @moduledoc """
  Database reads and transactions for auctions.

  Every write locks the auction row first. Unexpected database errors are raised,
  because the caller cannot know whether the commit happened.
  """

  import Ecto.Query

  alias AuctionHouse.Auctions.{Auction, Bid, Rules}
  alias AuctionHouse.Clock
  alias AuctionHouse.Repo

  def get_auction(id), do: Repo.get(Auction, id)

  def live_auction_ids do
    Repo.all(from a in Auction, where: a.status == :live, order_by: a.ends_at, select: a.id)
  end

  def get_bid(auction_id, bidder_id, request_id) do
    Repo.get_by(Bid, auction_id: auction_id, bidder_id: bidder_id, request_id: request_id)
  end

  def insert_draft(seller_id, attrs) do
    %Auction{seller_id: seller_id} |> Auction.draft_changeset(attrs) |> Repo.insert()
  end

  def update_draft(id, user_id, attrs) do
    Repo.transact(fn ->
      with {:ok, auction} <- lock(id),
           :ok <- Rules.check_edit(auction, user_id) do
        auction |> Auction.draft_changeset(attrs) |> Repo.update()
      end
    end)
  end

  @doc """
  Changes an auction that has no process yet. `decide` receives the locked row and
  returns `{:ok, changes}` or an error.
  """
  def transition(id, decide) do
    Repo.transact(fn ->
      with {:ok, auction} <- lock(id),
           {:ok, changes} <- decide.(auction) do
        write(id, changes)
        {:ok, struct!(auction, changes)}
      end
    end)
  end

  @doc """
  Saves changes decided from `auction`, the state held by its process.

  Returns `{:error, :stale}` if the row has changed since that state was loaded.
  """
  @spec save(Rules.auction(), Rules.changes()) :: :ok | {:error, :stale}
  def save(auction, changes) do
    result =
      Repo.transact(fn ->
        with {:ok, row} <- lock(auction.id),
             :ok <- check_current(row, auction) do
          write(auction.id, changes)
          {:ok, :saved}
        end
      end)

    case result do
      {:ok, :saved} -> :ok
      {:error, :stale} -> {:error, :stale}
      {:error, reason} -> raise "could not save auction #{auction.id}: #{inspect(reason)}"
    end
  end

  @doc """
  Saves a bid accepted from `auction`, the state held by its process, unless the
  same request is already stored.
  """
  @spec save_bid(Rules.auction(), Rules.attempt(), Rules.changes(), DateTime.t()) ::
          {:ok, Bid.t()} | {:duplicate, Bid.t()} | {:error, :request_conflict | :stale}
  def save_bid(auction, attempt, changes, now) do
    result =
      Repo.transact(fn ->
        with {:ok, row} <- lock(auction.id),
             :new <- check_repeated(row, attempt, now),
             :ok <- check_current(row, auction) do
          bid = insert_bid(auction.id, attempt, changes.version, now)
          write(auction.id, changes)
          {:ok, {:ok, bid}}
        end
      end)

    case result do
      {:ok, outcome} -> outcome
      {:error, reason} when reason in [:request_conflict, :stale] -> {:error, reason}
      {:error, reason} -> raise "could not save a bid on #{auction.id}: #{inspect(reason)}"
    end
  end

  defp lock(id) do
    case Repo.one(from a in Auction, where: a.id == ^id, lock: "FOR UPDATE") do
      nil -> {:error, :not_found}
      auction -> {:ok, auction}
    end
  end

  defp check_repeated(row, attempt, now) do
    case get_bid(row.id, attempt.bidder_id, attempt.request_id) do
      nil ->
        :new

      existing ->
        with {:duplicate, bid} <- Rules.check_bid(row, attempt, existing, now),
             do: {:ok, {:duplicate, bid}}
    end
  end

  defp check_current(%{status: :live, version: version}, %{version: version}), do: :ok
  defp check_current(_row, _auction), do: {:error, :stale}

  defp insert_bid(auction_id, attempt, version, now) do
    Repo.insert!(%Bid{
      auction_id: auction_id,
      bidder_id: attempt.bidder_id,
      amount: attempt.amount,
      request_id: attempt.request_id,
      auction_version: version,
      inserted_at: now
    })
  end

  defp write(id, changes) do
    set = changes |> Map.put(:updated_at, Clock.now()) |> Map.to_list()
    {1, _} = Repo.update_all(from(a in Auction, where: a.id == ^id), set: set)
    :ok
  end
end
