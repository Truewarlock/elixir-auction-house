defmodule AuctionHouse.KillPoints do
  @moduledoc """
  Kills an auction process at a chosen point in its code, once.

  The calls in `Auctions.Server` exist only when `:kill_points` is set at compile
  time, which only the test environment does.
  """

  def arm(auction_id, point), do: :persistent_term.put({__MODULE__, auction_id}, point)

  def reach(point, auction_id) do
    if :persistent_term.get({__MODULE__, auction_id}, nil) == point do
      :persistent_term.erase({__MODULE__, auction_id})
      Process.exit(self(), :kill)
    end

    :ok
  end
end
