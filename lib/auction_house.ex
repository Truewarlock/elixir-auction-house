defmodule AuctionHouse do
  @moduledoc """
  A live auction website. Bidding lives in `AuctionHouse.Auctions`, users in
  `AuctionHouse.Accounts`.
  """

  alias AuctionHouse.Repo

  @doc "Whether the application can serve requests, which needs the database."
  @spec healthy?() :: boolean()
  def healthy? do
    match?({:ok, _result}, Repo.query("SELECT 1", [], timeout: 2_000))
  rescue
    # The repo itself is not running.
    RuntimeError -> false
  end
end
