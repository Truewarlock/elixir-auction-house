defmodule AuctionHouseWeb.PageController do
  use AuctionHouseWeb, :controller

  def help(conn, _params), do: render(conn, :help, page_title: "How bidding works")
end
