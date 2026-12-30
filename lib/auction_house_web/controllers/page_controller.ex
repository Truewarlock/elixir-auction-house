defmodule AuctionHouseWeb.PageController do
  use AuctionHouseWeb, :controller

  def home(conn, _params) do
    render(conn, :home)
  end
end
