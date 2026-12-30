defmodule AuctionHouseWeb.MeLive.Bids do
  @moduledoc "The auctions the user has bid on: leading, outbid, won or lost."

  use AuctionHouseWeb, :live_view

  import AuctionHouseWeb.AuctionComponents

  alias AuctionHouse.Auctions
  alias AuctionHouse.Money

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Auctions.subscribe_list()
    {:ok, socket |> assign(page_title: "My bids") |> load()}
  end

  @impl true
  def handle_info({:auction_listed, _event, snapshot}, socket) do
    known? = Enum.any?(socket.assigns.entries, &(&1.auction.id == snapshot.auction_id))
    # Or the user's first bid on an auction, made in another tab.
    mine? = match?(%{bidder_id: id} when id == socket.assigns.me, snapshot.newest_bid)
    {:noreply, if(known? or mine?, do: load(socket), else: socket)}
  end

  defp load(socket) do
    scope = socket.assigns.current_scope
    assign(socket, me: scope.user.id, entries: Auctions.list_my_bids(scope))
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope}>
      <h1 class="font-serif text-3xl">My bids</h1>
      <p :if={@entries == []}>
        You haven't bid on anything yet.
        <.link navigate={~p"/"} class="link link-primary">See live auctions</.link>
      </p>
      <ul id="my-bids" class="divide-y divide-base-300">
        <li
          :for={%{auction: auction} = entry <- @entries}
          :key={auction.id}
          id={"my-bid-#{auction.id}"}
          class="flex flex-wrap items-center justify-between gap-x-4 gap-y-2 py-3"
        >
          <.link navigate={~p"/auctions/#{auction.id}"} class="link wrap-anywhere">
            {auction.title}
          </.link>
          <.state_badge state={entry.standing} />
          <span class="basis-full text-sm text-base-content/75 tabular-nums">
            Your highest bid {Money.format(entry.amount)}, {if auction.status == :closed,
              do: "sold for",
              else: "price now"} {Money.format(auction.current_price)}
          </span>
        </li>
      </ul>
    </Layouts.app>
    """
  end
end
