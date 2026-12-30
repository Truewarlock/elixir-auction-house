defmodule AuctionHouseWeb.Presence do
  @moduledoc """
  Counts who is watching an auction: one per user, or one per session for guests.
  Only the number may be shown.
  """

  use Phoenix.Presence, otp_app: :auction_house, pubsub_server: AuctionHouse.PubSub

  alias AuctionHouse.Accounts.Scope

  @doc "Counts the calling LiveView, which then receives `presence_diff` broadcasts."
  def watch(auction_id, scope, guest_id) do
    :ok = Phoenix.PubSub.subscribe(AuctionHouse.PubSub, topic(auction_id))
    {:ok, _ref} = track(self(), topic(auction_id), key(scope, guest_id), %{})
    :ok
  end

  def count(auction_id), do: auction_id |> topic() |> list() |> map_size()

  defp key(%Scope{user: user}, _guest_id), do: "user:" <> user.id
  defp key(nil, guest_id), do: "guest:" <> guest_id

  defp topic(auction_id), do: "viewers:" <> auction_id
end
