defmodule AuctionHouse.Auctions.Registry do
  @moduledoc "Unique names for each auction's server and supervisor."

  def child_spec(_opts), do: Registry.child_spec(keys: :unique, name: __MODULE__)

  def via(kind, auction_id), do: {:via, Registry, {__MODULE__, {kind, auction_id}}}

  # Not `Registry.lookup/2`, which can still return a process that has just died.
  def whereis(kind, auction_id), do: GenServer.whereis(via(kind, auction_id))
end
