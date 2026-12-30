defmodule AuctionHouseWeb.HealthController do
  use AuctionHouseWeb, :controller

  def show(conn, _params) do
    if AuctionHouse.healthy?(),
      do: text(conn, "ok"),
      else: conn |> put_status(:service_unavailable) |> text("database unavailable")
  end
end
