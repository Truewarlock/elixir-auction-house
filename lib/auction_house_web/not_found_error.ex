defmodule AuctionHouseWeb.NotFoundError do
  @moduledoc "Raised by pages for things that do not exist or are not visible. Shows a 404."
  defexception message: "not found", plug_status: 404
end
