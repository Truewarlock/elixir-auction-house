defmodule AuctionHouse.TestClock do
  @moduledoc """
  A clock tests can stop and move. It shows the real time until it is set.

  It is global, so tests that set it must not be async.
  """

  @behaviour AuctionHouse.Clock

  @impl true
  def now, do: :persistent_term.get(__MODULE__, nil) || DateTime.utc_now()

  def set(%DateTime{} = time), do: :persistent_term.put(__MODULE__, time)
  def reset, do: :persistent_term.erase(__MODULE__)
end
