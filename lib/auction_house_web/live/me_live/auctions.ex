defmodule AuctionHouseWeb.MeLive.Auctions do
  @moduledoc "The user's own auctions, grouped by status."

  use AuctionHouseWeb, :live_view

  import AuctionHouseWeb.AuctionComponents

  alias AuctionHouse.Auctions
  alias AuctionHouse.Money

  @groups [live: "Live", draft: "Drafts", closed: "Ended", cancelled: "Cancelled"]

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Auctions.subscribe_list()
    {:ok, socket |> assign(page_title: "My auctions", groups: @groups) |> load()}
  end

  @impl true
  def handle_info({:auction_listed, _event, %{auction_id: id}}, socket) do
    mine? = Enum.any?(socket.assigns.auctions, &(&1.id == id))
    {:noreply, if(mine?, do: load(socket), else: socket)}
  end

  defp load(socket),
    do: assign(socket, auctions: Auctions.list_my_auctions(socket.assigns.current_scope))

  defp result(%{status: :closed, current_price: nil}), do: "Unsold"
  defp result(%{status: :closed} = auction), do: "Sold for #{Money.format(auction.current_price)}"
  defp result(%{status: :live, current_price: nil}), do: "No bids yet"
  defp result(%{status: :live} = auction), do: "At #{Money.format(auction.current_price)}"
  defp result(auction), do: "Starts at #{Money.format(auction.start_price)}"

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope}>
      <div class="flex flex-wrap items-center justify-between gap-4">
        <h1 class="font-serif text-3xl">My auctions</h1>
        <.button navigate={~p"/auctions/new"}>Sell an item</.button>
      </div>
      <p :if={@auctions == []}>You haven't listed anything yet.</p>
      <section
        :for={{status, title} <- @groups}
        :if={Enum.any?(@auctions, &(&1.status == status))}
        id={"my-#{status}"}
        class="space-y-2"
      >
        <h2 class="text-lg font-medium">{title}</h2>
        <ul class="divide-y divide-base-300">
          <li
            :for={auction <- @auctions}
            :if={auction.status == status}
            class="flex flex-wrap items-center justify-between gap-x-4 gap-y-1 py-3"
          >
            <.link navigate={~p"/auctions/#{auction.id}"} class="link wrap-anywhere">
              {auction.title}
            </.link>
            <span class="tabular-nums">
              {result(auction)}<span :if={auction.bid_count > 0}>, {bid_count(auction.bid_count)}</span>
            </span>
          </li>
        </ul>
      </section>
    </Layouts.app>
    """
  end
end
