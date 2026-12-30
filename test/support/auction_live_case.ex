defmodule AuctionHouseWeb.AuctionLiveCase do
  @moduledoc "For LiveView tests with auction processes. See `AuctionHouse.AuctionCase`."

  use ExUnit.CaseTemplate

  import Phoenix.ConnTest, only: [build_conn: 0]

  using do
    quote do
      use AuctionHouse.AuctionCase, async: false
      use AuctionHouseWeb, :verified_routes

      import AuctionHouseWeb.AuctionLiveCase
      import Phoenix.ConnTest
      import Phoenix.LiveViewTest
      import Plug.Conn

      @endpoint AuctionHouseWeb.Endpoint
    end
  end

  @doc "A browser session of the scope's user, or of a guest."
  def browser(nil), do: build_conn()
  def browser(scope), do: AuctionHouseWeb.ConnCase.log_in_user(build_conn(), scope.user)
end
