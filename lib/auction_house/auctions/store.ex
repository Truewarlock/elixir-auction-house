defmodule AuctionHouse.Auctions.Store do
  @moduledoc """
  Database reads and transactions for auctions.

  Every write locks the auction row first. Unexpected database errors are raised,
  because the caller cannot know whether the commit happened.
  """

  import Ecto.Query

  alias AuctionHouse.Accounts.User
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

  @doc "One page of live auctions, ending soonest first. Page numbers start at 1."
  def list_live(page, per_page) do
    live = from a in Auction, where: a.status == :live
    pages = max(ceil(Repo.aggregate(live, :count) / per_page), 1)
    page = page |> max(1) |> min(pages)

    auctions =
      Repo.all(
        from a in live,
          order_by: [a.ends_at, a.id],
          limit: ^per_page,
          offset: ^((page - 1) * per_page)
      )

    %{auctions: auctions, page: page, pages: pages}
  end

  def list_by_seller(seller_id) do
    Repo.all(from a in Auction, where: a.seller_id == ^seller_id, order_by: [desc: a.inserted_at])
  end

  @doc "Auctions the user has bid on, each with the user's highest bid."
  def list_by_bidder(bidder_id) do
    highest =
      from b in Bid,
        where: b.bidder_id == ^bidder_id,
        group_by: b.auction_id,
        select: %{auction_id: b.auction_id, amount: max(b.amount)}

    Repo.all(
      from a in Auction,
        join: b in subquery(highest),
        on: b.auction_id == a.id,
        order_by: [desc: a.ends_at],
        select: {a, b.amount}
    )
  end

  @doc """
  The newest bids of a loaded auction. Bids made since it was loaded are left out,
  because their updates are still to come.
  """
  def list_bids(auction, limit) do
    Repo.all(
      from b in Bid,
        where: b.auction_id == ^auction.id and b.auction_version <= ^auction.version,
        order_by: [desc: b.auction_version],
        limit: ^limit
    )
  end

  @doc "The auction's bidders in order of their first bid."
  def list_bidder_ids(auction) do
    Repo.all(
      from b in Bid,
        where: b.auction_id == ^auction.id and b.auction_version <= ^auction.version,
        group_by: b.bidder_id,
        order_by: min(b.auction_version),
        select: b.bidder_id
    )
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
  Publishes a draft, unless the seller already has `max_live` live auctions.

  Locking the seller makes simultaneous publications wait for each other. The lock
  still allows bids, which only refer to the user.
  """
  def publish(id, seller_id, max_live, now) do
    Repo.transact(fn ->
      Repo.one!(
        from u in User, where: u.id == ^seller_id, select: u.id, lock: "FOR NO KEY UPDATE"
      )

      with {:ok, auction} <- lock(id),
           {:ok, changes} <- Rules.publish(auction, seller_id, now),
           :ok <- check_live_count(seller_id, max_live) do
        write(id, changes)
        {:ok, struct!(auction, changes)}
      end
    end)
  end

  defp check_live_count(seller_id, max_live) do
    live = from a in Auction, where: a.seller_id == ^seller_id and a.status == :live
    if Repo.aggregate(live, :count) < max_live, do: :ok, else: {:error, :too_many_live}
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
