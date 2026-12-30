defmodule AuctionHouse.Clock do
  @moduledoc """
  The current time. Tests replace the implementation with a clock they can move.
  """

  @callback now() :: DateTime.t()

  @doc "The configured implementation."
  @spec impl() :: module()
  def impl, do: Application.get_env(:auction_house, :clock, __MODULE__.Real)

  @spec now() :: DateTime.t()
  def now, do: impl().now()

  defmodule Real do
    @moduledoc false
    @behaviour AuctionHouse.Clock

    @impl true
    def now, do: DateTime.utc_now()
  end
end
