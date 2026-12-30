defmodule AuctionHouse.Auctions.Events do
  @moduledoc """
  Topics and messages for live updates. Only committed changes may be announced.

    * `auction:<id>` receives `{:auction_updated, snapshot}` after every change.
    * `auctions` receives `{:auction_listed, event, snapshot}`, where `event` is
      `:published`, `:price_changed`, `:closed`, `:cancelled` or `:loaded`.

  `:loaded` repeats the committed state when a process starts, because the previous
  one may have died between a commit and its announcement.

  `newest_bid` is `nil` when the change was not a bid.
  """

  alias AuctionHouse.Auctions.Rules
  alias Phoenix.PubSub

  @pubsub AuctionHouse.PubSub

  def subscribe(auction_id), do: PubSub.subscribe(@pubsub, topic(auction_id))
  def subscribe_list, do: PubSub.subscribe(@pubsub, "auctions")

  @doc """
  Announces a change. A failed broadcast is ignored: it never affects a bid.
  """
  def announce(auction, event, newest_bid \\ nil) do
    snapshot = snapshot(auction, newest_bid)
    _ = PubSub.broadcast(@pubsub, topic(auction.id), {:auction_updated, snapshot})
    _ = PubSub.broadcast(@pubsub, "auctions", {:auction_listed, event, snapshot})
    :ok
  end

  defp snapshot(auction, newest_bid) do
    %{
      auction_id: auction.id,
      status: auction.status,
      current_price: auction.current_price,
      bid_count: auction.bid_count,
      minimum_bid: Rules.minimum_bid(auction),
      ends_at: auction.ends_at,
      version: auction.version,
      newest_bid: newest_bid && Map.take(newest_bid, [:id, :bidder_id, :amount, :inserted_at])
    }
  end

  defp topic(auction_id), do: "auction:" <> auction_id
end
