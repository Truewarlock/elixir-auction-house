defmodule AuctionHouse.AuctionInvariants do
  @moduledoc """
  Checks the bidding invariants from the specification, independently of `Rules`.

  Works on structs or plain maps, so it serves both in-memory and database tests.
  """

  import ExUnit.Assertions

  @doc "Invariants 1 to 4: price and leader, count, increments, alternating bidders."
  def assert_invariants(auction, bids) do
    bids = Enum.sort_by(bids, & &1.auction_version)
    highest = Enum.max_by(bids, & &1.amount, fn -> %{amount: nil, bidder_id: nil} end)

    assert auction.current_price == highest.amount, "1: price is not the highest bid"
    assert auction.leader_id == highest.bidder_id, "1: leader is not the highest bidder"
    assert auction.bid_count == length(bids), "2: bid_count is not the number of bids"

    for [previous, next] <- Enum.chunk_every(bids, 2, 1, :discard) do
      assert next.amount >= previous.amount + auction.increment, "3: increment too small"
      assert next.bidder_id != previous.bidder_id, "4: consecutive bids by one bidder"
    end

    :ok
  end
end
