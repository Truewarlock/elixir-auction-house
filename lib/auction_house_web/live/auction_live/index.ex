defmodule AuctionHouseWeb.AuctionLive.Index do
  @moduledoc "All live auctions, ending soonest first."

  use AuctionHouseWeb, :live_view

  import AuctionHouseWeb.AuctionComponents

  alias AuctionHouse.Auctions
  alias AuctionHouse.Clock

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Auctions.subscribe_list()
    {:ok, assign(socket, page_title: "Live auctions")}
  end

  @impl true
  def handle_params(params, _uri, socket), do: {:noreply, load(socket, page_number(params))}

  @impl true
  def handle_info({:auction_listed, event, snapshot}, socket)
      when event in [:price_changed, :loaded] do
    auctions =
      Enum.map(socket.assigns.auctions, fn auction ->
        if auction.id == snapshot.auction_id and snapshot.version > auction.version,
          do: Map.merge(auction, Map.take(snapshot, changing_fields())),
          else: auction
      end)

    # A late bid may have moved an auction's end past the next one's.
    auctions = Enum.sort_by(auctions, & &1.ends_at, DateTime)
    {:noreply, assign(socket, auctions: auctions, server_now: Clock.now())}
  end

  def handle_info({:auction_listed, _published_or_gone, _snapshot}, socket),
    do: {:noreply, load(socket, socket.assigns.page)}

  defp changing_fields, do: [:current_price, :bid_count, :ends_at, :version]

  defp load(socket, page),
    do:
      assign(socket, [server_now: Clock.now()] ++ Map.to_list(Auctions.list_live_auctions(page)))

  defp page_number(%{"page" => text}) when is_binary(text) do
    case Integer.parse(text) do
      {number, ""} -> number
      _invalid -> 1
    end
  end

  defp page_number(_params), do: 1

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} wide>
      <div class="flex flex-wrap items-end justify-between gap-4">
        <div>
          <h1 class="font-serif text-3xl sm:text-4xl">Live auctions</h1>
          <p class="mt-1 text-base-content/75">Ending soonest first. Prices update as people bid.</p>
        </div>
        <.button navigate={~p"/auctions/new"}>Sell an item</.button>
      </div>

      <p :if={@auctions == []} id="no-auctions" class="rounded-box border border-base-300 p-8">
        Nothing is up for auction right now. Sell something to start the first one.
      </p>

      <ul id="auctions" class="grid gap-4 sm:grid-cols-2 lg:grid-cols-3">
        <li
          :for={auction <- @auctions}
          :key={auction.id}
          id={"auction-#{auction.id}"}
          class="relative flex flex-col justify-between gap-6 rounded-box border border-base-300 bg-base-100 p-5 focus-within:outline-2 focus-within:outline-primary hover:border-primary"
        >
          <h2 class="text-lg font-medium leading-snug wrap-anywhere">
            <.link navigate={~p"/auctions/#{auction.id}"} class="after:absolute after:inset-0">
              {auction.title}
            </.link>
          </h2>
          <div class="flex items-end justify-between gap-4">
            <div>
              <.price auction={auction} />
              <span class="text-sm text-base-content/75">{bid_count(auction.bid_count)}</span>
            </div>
            <div class="text-right text-sm">
              <span class="block text-base-content/75">Ends in</span>
              <.countdown
                id={"countdown-#{auction.id}"}
                ends_at={auction.ends_at}
                server_now={@server_now}
                class="font-medium"
              />
            </div>
          </div>
        </li>
      </ul>

      <nav :if={@pages > 1} aria-label="Pages" class="flex items-center justify-center gap-4">
        <.button :if={@page > 1} patch={~p"/?page=#{@page - 1}"}>Previous</.button>
        <span>Page {@page} of {@pages}</span>
        <.button :if={@page < @pages} patch={~p"/?page=#{@page + 1}"}>Next</.button>
      </nav>
    </Layouts.app>
    """
  end
end
