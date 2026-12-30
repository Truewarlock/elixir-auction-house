defmodule AuctionHouse.Auctions.Rules do
  @moduledoc """
  The auction rules as pure functions: no processes, database or clock calls.

  Functions take the auction as any map with the `Auction` fields and the current
  time as an argument. Those that change an auction return `{:ok, changes}`, where
  `changes` is a map of the fields to store.
  """

  alias AuctionHouse.Auctions.Auction

  @extension_seconds 30
  @max_amount Auction.max_amount()

  @type auction :: Auction.t() | map()
  @type changes :: map()
  @type attempt :: %{
          bidder_id: Ecto.UUID.t(),
          amount: term(),
          request_id: Ecto.UUID.t()
        }
  @type bid_error ::
          :request_conflict
          | :auction_ended
          | :own_auction
          | :already_leading
          | :invalid_amount
          | {:too_low, pos_integer()}

  @doc "The lowest amount the next bid may have, in cents."
  @spec minimum_bid(auction()) :: pos_integer()
  def minimum_bid(%{current_price: nil, start_price: start_price}), do: start_price
  def minimum_bid(%{current_price: price, increment: increment}), do: price + increment

  @doc """
  Decides a bid. The first failing check wins.

  `existing` is the stored bid with the same auction, bidder and `request_id`, or
  `nil`. It is checked first, because a retry of a successful bid would otherwise
  return `:already_leading`.
  """
  @spec check_bid(auction(), attempt(), existing, DateTime.t()) ::
          {:ok, changes()} | {:duplicate, existing} | {:error, bid_error()}
        when existing: map() | nil
  def check_bid(auction, attempt, existing, now)

  def check_bid(_auction, %{amount: amount}, %{amount: amount} = existing, _now),
    do: {:duplicate, existing}

  def check_bid(_auction, _attempt, %{}, _now), do: {:error, :request_conflict}

  def check_bid(auction, %{bidder_id: bidder_id, amount: amount}, nil, now) do
    cond do
      not open?(auction, now) -> {:error, :auction_ended}
      bidder_id == auction.seller_id -> {:error, :own_auction}
      bidder_id == auction.leader_id -> {:error, :already_leading}
      not valid_amount?(amount) -> {:error, :invalid_amount}
      amount < minimum_bid(auction) -> {:error, {:too_low, minimum_bid(auction)}}
      true -> {:ok, accept(auction, bidder_id, amount, now)}
    end
  end

  defp accept(auction, bidder_id, amount, now) do
    %{
      current_price: amount,
      leader_id: bidder_id,
      bid_count: auction.bid_count + 1,
      ends_at: extend(auction.ends_at, now),
      version: auction.version + 1
    }
  end

  @doc "Whether the auction accepts bids at `now`. It has ended exactly at `ends_at`."
  @spec open?(auction(), DateTime.t()) :: boolean()
  def open?(%{status: :live, ends_at: ends_at}, now), do: DateTime.before?(now, ends_at)
  def open?(_auction, _now), do: false

  @doc "Whether the seller may edit the auction."
  @spec check_edit(auction(), Ecto.UUID.t()) :: :ok | {:error, :not_seller | :not_draft}
  def check_edit(auction, user_id) do
    cond do
      user_id != auction.seller_id -> {:error, :not_seller}
      auction.status != :draft -> {:error, :not_draft}
      true -> :ok
    end
  end

  @doc "Publishes a draft. The version starts counting with the next change."
  @spec publish(auction(), Ecto.UUID.t(), DateTime.t()) ::
          {:ok, changes()} | {:error, :not_seller | :not_draft}
  def publish(auction, user_id, now) do
    with :ok <- check_edit(auction, user_id) do
      {:ok, %{status: :live, ends_at: DateTime.add(now, auction.duration_seconds, :second)}}
    end
  end

  @doc "Cancels a draft, or a live auction that has no bids and has not ended."
  @spec cancel(auction(), Ecto.UUID.t(), DateTime.t()) ::
          {:ok, changes()} | {:error, :not_seller | :has_bids | :auction_ended}
  def cancel(auction, user_id, now) do
    cond do
      user_id != auction.seller_id -> {:error, :not_seller}
      auction.status == :draft -> {:ok, %{status: :cancelled}}
      not open?(auction, now) -> {:error, :auction_ended}
      auction.bid_count > 0 -> {:error, :has_bids}
      true -> {:ok, %{status: :cancelled, version: auction.version + 1}}
    end
  end

  @doc "Closes a live auction whose time has run out."
  @spec close(auction(), DateTime.t()) :: {:ok, changes()} | {:error, :not_live | :not_due}
  def close(auction, now) do
    cond do
      auction.status != :live -> {:error, :not_live}
      open?(auction, now) -> {:error, :not_due}
      true -> {:ok, %{status: :closed, closed_at: now, version: auction.version + 1}}
    end
  end

  @doc """
  Gives bidders time after a crash or outage: a live auction loaded with less than
  30 seconds left, or already past its end, gets 30 seconds from `now`.
  """
  @spec recover(auction(), DateTime.t()) :: {:ok, changes()} | :unchanged
  def recover(%{status: :live} = auction, now) do
    case extend(auction.ends_at, now) do
      ends_at when ends_at == auction.ends_at -> :unchanged
      ends_at -> {:ok, %{ends_at: ends_at, version: auction.version + 1}}
    end
  end

  def recover(_auction, _now), do: :unchanged

  @doc "The result of a closed auction."
  @spec result(auction()) :: {:won, Ecto.UUID.t()} | :unsold | :not_closed
  def result(%{status: :closed, leader_id: nil}), do: :unsold
  def result(%{status: :closed, leader_id: leader_id}), do: {:won, leader_id}
  def result(_auction), do: :not_closed

  @doc "How the auction stands for someone who has bid on it."
  @spec standing(auction(), Ecto.UUID.t()) :: :leading | :outbid | :won | :lost
  def standing(%{status: :closed, leader_id: user_id}, user_id), do: :won
  def standing(%{status: :closed}, _user_id), do: :lost
  def standing(%{leader_id: user_id}, user_id), do: :leading
  def standing(_auction, _user_id), do: :outbid

  # With less than 30 seconds left, the end moves to 30 seconds from now.
  defp extend(ends_at, now) do
    earliest_end = DateTime.add(now, @extension_seconds, :second)
    if DateTime.before?(ends_at, earliest_end), do: earliest_end, else: ends_at
  end

  defp valid_amount?(amount), do: is_integer(amount) and amount in 1..@max_amount
end
