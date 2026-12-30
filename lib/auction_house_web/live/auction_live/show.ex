defmodule AuctionHouseWeb.AuctionLive.Show do
  @moduledoc """
  One auction: price, countdown, bidding, newest bids and number of viewers.

  Bidder IDs stay on the server. The page shows "Bidder 1", "Bidder 2" and "You".
  """

  use AuctionHouseWeb, :live_view

  import AuctionHouseWeb.AuctionComponents

  alias AuctionHouse.Auctions
  alias AuctionHouse.Clock
  alias AuctionHouse.Money
  alias AuctionHouseWeb.{NotFoundError, Presence}

  @shown_bids 20
  @retry_ms 500
  @crash_button Application.compile_env(:auction_house, :crash_button, false)

  @impl true
  def mount(%{"id" => id}, session, socket) do
    # Subscribing comes first, or a change between the two could be missed.
    if connected?(socket), do: Auctions.subscribe(id)

    socket =
      socket
      |> assign(me: socket.assigns.current_scope && socket.assigns.current_scope.user.id)
      |> assign(amount: "", bidding: :idle, attempt: nil, notice: nil, announcement: nil)
      |> assign(viewers: nil, crash_button: @crash_button)
      # Clicks before this would be lost silently, so the buttons wait for it.
      |> assign(ready?: connected?(socket))
      |> load(id)

    {:ok, watch(socket, session)}
  end

  defp load(socket, id) do
    case Auctions.get_auction_page(socket.assigns.current_scope, id) do
      {:ok, %{auction: auction, bids: bids, bidder_ids: bidder_ids}} ->
        numbers = bidder_ids |> Enum.with_index(1) |> Map.new()

        socket
        |> assign(page_title: auction.title, numbers: numbers, bids: bids)
        |> put_auction(auction)

      {:error, :not_found} ->
        raise NotFoundError
    end
  end

  defp watch(socket, session) do
    %{auction: %{id: id}, current_scope: scope} = socket.assigns

    if connected?(socket) do
      :ok = Presence.watch(id, scope, session["guest_id"])
      assign(socket, viewers: Presence.count(id))
    else
      socket
    end
  end

  defp put_auction(socket, auction) do
    assign(socket,
      auction: auction,
      minimum: Auctions.minimum_bid(auction),
      standing: standing(auction, socket.assigns),
      seller?: Auctions.seller?(socket.assigns.current_scope, auction),
      server_now: Clock.now()
    )
  end

  # Only for users who have bid.
  defp standing(auction, %{me: me, numbers: numbers}) when is_map_key(numbers, me),
    do: Auctions.standing(auction, me)

  defp standing(_auction, _assigns), do: nil

  @impl true
  def handle_event("typing", %{"amount" => amount}, socket) when is_binary(amount),
    do: {:noreply, assign(socket, amount: amount)}

  def handle_event("bid", _params, %{assigns: %{me: nil}} = socket) do
    {:noreply,
     socket |> put_flash(:error, "Log in to bid.") |> push_navigate(to: ~p"/users/log-in")}
  end

  # The bidder is always the logged-in user. Other parameters are ignored.
  def handle_event("bid", %{"amount" => text}, %{assigns: %{bidding: :idle}} = socket) do
    case Money.parse(text) do
      {:ok, amount} ->
        attempt = %{amount: amount, request_id: Ecto.UUID.generate()}

        {:noreply,
         socket |> assign(bidding: :sending, attempt: attempt, notice: nil) |> send_bid()}

      :error ->
        {:noreply, notice(socket, :error, "Enter an amount in euros, such as 12 or 12.50.")}
    end
  end

  # A bid is already being sent.
  def handle_event("bid", _params, socket), do: {:noreply, socket}

  def handle_event("publish", _params, socket) do
    %{current_scope: scope, auction: %{id: id}} = socket.assigns

    case scope && Auctions.publish_auction(scope, id) do
      {:ok, _auction} ->
        {:noreply, socket |> load(id) |> put_flash(:info, "Your auction is live.")}

      {:error, :too_many_live} ->
        {:noreply, put_flash(socket, :error, "You can have up to 20 live auctions at a time.")}

      _not_allowed ->
        {:noreply, socket |> load(id) |> put_flash(:error, "This auction can't be published.")}
    end
  end

  def handle_event("cancel", _params, socket) do
    %{current_scope: scope, auction: %{id: id}} = socket.assigns

    case scope && Auctions.cancel_auction(scope, id) do
      :ok ->
        {:noreply, socket |> load(id) |> put_flash(:info, "The auction is cancelled.")}

      {:error, :has_bids} ->
        {:noreply,
         socket |> load(id) |> put_flash(:error, "An auction with bids can't be cancelled.")}

      _not_allowed ->
        {:noreply, socket |> load(id) |> put_flash(:error, "This auction can't be cancelled.")}
    end
  end

  # Compiled only in development, so that the event does not exist elsewhere.
  if @crash_button do
    def handle_event("crash", _params, socket) do
      :ok = Auctions.crash_auction(socket.assigns.auction.id)
      {:noreply, put_flash(socket, :info, "The auction process was killed.")}
    end
  end

  # Runs outside this process, so that the page keeps updating during the call.
  defp send_bid(socket) do
    %{current_scope: scope, auction: %{id: id}, attempt: attempt} = socket.assigns

    start_async(socket, :bid, fn ->
      Auctions.place_bid(scope, id, attempt.amount, attempt.request_id)
    end)
  end

  @impl true
  def handle_async(:bid, {:ok, {:ok, bid}}, socket) do
    {:noreply,
     socket
     |> finish(:success, "Your bid of #{Money.format(bid.amount)} was accepted.")
     |> assign(amount: "")
     |> push_event("bid-accepted", %{})}
  end

  def handle_async(:bid, {:ok, {:error, :unknown_outcome}}, socket), do: check_bid(socket)
  def handle_async(:bid, {:exit, _reason}, socket), do: check_bid(socket)

  # While checking, these say nothing about the first attempt, so keep asking.
  def handle_async(:bid, {:ok, {:error, reason}}, %{assigns: %{bidding: :checking}} = socket)
      when reason in [:temporarily_unavailable, :rate_limited],
      do: check_bid(socket)

  def handle_async(:bid, {:ok, {:error, reason}}, socket),
    do: {:noreply, finish(socket, :error, error_text(reason))}

  defp finish(socket, kind, text),
    do: socket |> assign(bidding: :idle, attempt: nil) |> notice(kind, text)

  # Asks again with the same request ID, so the bid can't be placed twice.
  defp check_bid(socket) do
    Process.send_after(self(), :retry_bid, @retry_ms)
    {:noreply, assign(socket, bidding: :checking)}
  end

  defp notice(socket, kind, text), do: assign(socket, notice: {kind, text})

  defp error_text(:auction_ended), do: "This auction has ended. Your bid was not placed."
  defp error_text(:own_auction), do: "You can't bid on your own auction."
  defp error_text(:already_leading), do: "You are already the highest bidder."
  defp error_text(:invalid_amount), do: "Enter an amount between €0.01 and €1,000,000.00."
  defp error_text(:rate_limited), do: "Too many bids at once. Wait a second, then try again."

  defp error_text({:too_low, minimum}),
    do: "Not enough: the minimum bid is now #{Money.format(minimum)}."

  defp error_text(_reason), do: "Your bid was not placed. Try again in a moment."

  @impl true
  def handle_info(:retry_bid, socket) do
    socket = load(socket, socket.assigns.auction.id)
    {:noreply, if(socket.assigns.attempt, do: send_bid(socket), else: socket)}
  end

  def handle_info({:auction_updated, snapshot}, socket) do
    %{auction: auction, standing: before} = socket.assigns

    cond do
      # Publishing does not change the version.
      auction.status == :draft and snapshot.status != :draft ->
        {:noreply, load(socket, auction.id)}

      snapshot.version <= auction.version ->
        {:noreply, socket}

      true ->
        {:noreply, socket |> update_auction(snapshot) |> announce(auction, before)}
    end
  end

  def handle_info(%{event: "presence_diff"}, socket),
    do: {:noreply, assign(socket, viewers: Presence.count(socket.assigns.auction.id))}

  defp update_auction(socket, snapshot) do
    %{auction: auction, bids: bids, numbers: numbers} = socket.assigns
    next? = snapshot.version == auction.version + 1
    changed = Map.take(snapshot, [:status, :current_price, :bid_count, :ends_at, :version])

    case snapshot.newest_bid do
      %{bidder_id: bidder_id} = bid when next? ->
        socket
        |> assign(bids: Enum.take([bid | bids], @shown_bids))
        |> assign(numbers: Map.put_new(numbers, bidder_id, map_size(numbers) + 1))
        |> put_auction(auction |> Map.merge(changed) |> Map.put(:leader_id, bidder_id))

      nil when snapshot.bid_count == auction.bid_count ->
        put_auction(socket, Map.merge(auction, changed))

      # An update was missed.
      _gap ->
        load(socket, auction.id)
    end
  end

  # For screen readers. Changes that need no announcement leave the text alone.
  defp announce(socket, before, standing_before) do
    %{auction: auction, standing: standing} = socket.assigns

    text =
      cond do
        auction.status == :cancelled ->
          "This auction was cancelled."

        auction.status == :closed ->
          "The auction has ended. #{result_text(auction, standing)}"

        auction.current_price == before.current_price ->
          socket.assigns.announcement

        standing_before == :leading and standing == :outbid ->
          "You have been outbid. #{price_text(auction)}"

        standing == :leading ->
          "You are leading. #{price_text(auction)}"

        true ->
          price_text(auction)
      end

    assign(socket, announcement: text)
  end

  defp price_text(auction), do: "The price is now #{Money.format(auction.current_price)}."

  defp result_text(_auction, :won), do: "You won."
  defp result_text(_auction, :lost), do: "You did not win."
  defp result_text(%{current_price: nil}, _standing), do: "There were no bids."
  defp result_text(auction, _standing), do: "It sold for #{Money.format(auction.current_price)}."

  defp bidder(me, _numbers, me), do: "You"
  defp bidder(id, numbers, _me), do: "Bidder #{Map.fetch!(numbers, id)}"

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} wide>
      <div id="announcement" role="status" class="sr-only">{@announcement}</div>
      <div id="countdown-announcement" role="status" class="sr-only" phx-update="ignore"></div>

      <div class="grid gap-8 lg:grid-cols-[minmax(0,1fr)_24rem]">
        <div class="space-y-4">
          <.state_badge state={@auction.status} />
          <h1 class="font-serif text-3xl leading-tight wrap-anywhere sm:text-4xl">
            {@auction.title}
          </h1>
          <p :if={@viewers} id="viewers" class="text-sm text-base-content/75">
            {if @viewers == 1, do: "1 person watching", else: "#{@viewers} people watching"}
          </p>
          <p
            :if={@auction.description != ""}
            id="description"
            class="max-w-prose whitespace-pre-line wrap-anywhere"
            phx-no-format
          >{@auction.description}</p>
        </div>

        <section
          aria-label="Bidding"
          class="space-y-5 rounded-box border border-base-300 p-5 lg:row-span-2 lg:self-start"
        >
          <div class="flex items-start justify-between gap-4">
            <div id="price">
              <.price auction={@auction} />
              <span class="text-sm text-base-content/75">{bid_count(@auction.bid_count)}</span>
            </div>
            <div :if={@auction.status == :live} class="text-right">
              <span class="block text-sm text-base-content/75">Ends in</span>
              <.countdown
                id="countdown"
                ends_at={@auction.ends_at}
                server_now={@server_now}
                announcer="countdown-announcement"
                class="text-2xl font-semibold"
              />
            </div>
          </div>

          <p :if={@standing} id="standing" class="flex items-center gap-2">
            <.state_badge state={@standing} />
            <span>{standing_text(@standing)}</span>
          </p>

          <.bidding :if={@auction.status == :live and not @seller?} {assigns} />
          <.seller_actions :if={@seller?} auction={@auction} ready?={@ready?} />
          <p :if={@auction.status == :closed} id="result">{result_text(@auction, @standing)}</p>
          <p :if={@auction.status == :cancelled} id="result">The seller cancelled this auction.</p>

          <button
            :if={@crash_button and @auction.status == :live}
            id="crash"
            type="button"
            phx-click="crash"
            disabled={not @ready?}
            class="btn btn-outline btn-error btn-sm"
          >
            Crash this auction
          </button>
        </section>

        <section :if={@auction.status != :draft} aria-labelledby="bids-heading" class="space-y-3">
          <h2 id="bids-heading" class="text-lg font-medium">Latest bids</h2>
          <p :if={@bids == []}>No bids yet.</p>
          <ol id="bids" class="divide-y divide-base-300">
            <li
              :for={bid <- @bids}
              :key={bid.id}
              id={"bid-#{bid.id}"}
              class="flex flex-wrap justify-between gap-x-4 py-2"
            >
              <span class={bid.bidder_id == @me && "font-semibold"}>
                {bidder(bid.bidder_id, @numbers, @me)}
              </span>
              <span class="tabular-nums">{Money.format(bid.amount)}</span>
              <time
                datetime={DateTime.to_iso8601(bid.inserted_at)}
                class="basis-full text-sm text-base-content/75 tabular-nums"
              >
                {time(bid.inserted_at)}
              </time>
            </li>
          </ol>
        </section>
      </div>
    </Layouts.app>
    """
  end

  defp standing_text(:leading), do: "You have the highest bid."
  defp standing_text(:outbid), do: "Someone has bid more than you."
  defp standing_text(:won), do: "You had the highest bid."
  defp standing_text(:lost), do: "Someone else had the highest bid."

  defp bidding(%{me: nil} = assigns) do
    ~H"""
    <p id="log-in-to-bid">
      <.link navigate={~p"/users/log-in"} class="link link-primary">Log in</.link>
      or <.link navigate={~p"/users/register"} class="link link-primary">register</.link>
      to bid. The minimum bid is {Money.format(@minimum)}.
    </p>
    """
  end

  defp bidding(assigns) do
    ~H"""
    <div id="bidding" phx-hook="BidForm" class="space-y-4">
      <fieldset
        disabled={not @ready? or @bidding != :idle or @standing == :leading}
        class="space-y-4"
      >
        <legend class="sr-only">Place a bid</legend>
        <button
          id="bid-minimum"
          type="button"
          phx-click="bid"
          phx-value-amount={Money.to_input(@minimum)}
          class="btn btn-primary btn-lg w-full disabled:bg-base-300 disabled:text-base-content/80"
        >
          Bid {Money.format(@minimum)}
        </button>
        <form id="bid-form" phx-change="typing" phx-submit="bid">
          <label for="bid-amount" class="mb-1 block text-sm">
            Or bid more, in euros (at least {Money.format(@minimum)})
          </label>
          <div class="flex gap-2">
            <input
              id="bid-amount"
              name="amount"
              type="text"
              inputmode="decimal"
              autocomplete="off"
              value={@amount}
              class="input min-w-0 flex-1"
            />
            <button
              id="bid-more"
              type="submit"
              class="btn btn-primary btn-soft disabled:bg-base-300 disabled:text-base-content/80"
            >Bid</button>
          </div>
        </form>
      </fieldset>
      <div id="bid-status" role="status" class="min-h-6">
        <p :if={@bidding == :sending}>Sending your bid…</p>
        <p :if={@bidding == :checking}>Checking your bid…</p>
        <.notice :if={@bidding == :idle and @notice} notice={@notice} />
      </div>
    </div>
    """
  end

  defp notice(%{notice: {kind, text}} = assigns) do
    assigns = assign(assigns, kind: kind, text: text)

    ~H"""
    <p class={["flex items-start gap-2", if(@kind == :error, do: "text-error", else: "text-success")]}>
      <.icon
        name={if @kind == :error, do: "hero-exclamation-circle", else: "hero-check-circle"}
        class="mt-0.5 size-5 shrink-0"
      />
      {@text}
    </p>
    """
  end

  defp seller_actions(assigns) do
    ~H"""
    <div id="seller-actions" class="space-y-3">
      <p :if={@auction.status == :draft}>
        Only you can see this draft. Once published it runs for {Enum.join(
          Tuple.to_list(duration(@auction.duration_seconds)),
          " "
        )} and can no longer be edited.
      </p>
      <p :if={@auction.status == :live}>
        You are selling this item. {if @auction.bid_count > 0,
          do: "It has bids, so it can't be cancelled."}
      </p>
      <div class="flex flex-wrap gap-2">
        <button
          :if={@auction.status == :draft}
          id="publish"
          type="button"
          phx-click="publish"
          disabled={not @ready?}
          phx-disable-with="Publishing…"
          class="btn btn-primary"
        >
          Publish
        </button>
        <.button :if={@auction.status == :draft} navigate={~p"/auctions/#{@auction.id}/edit"}>
          Edit
        </.button>
        <button
          :if={@auction.status == :draft or (@auction.status == :live and @auction.bid_count == 0)}
          id="cancel"
          type="button"
          phx-click="cancel"
          disabled={not @ready?}
          data-confirm="Cancel this auction? This can't be undone."
          class="btn btn-ghost"
        >
          Cancel auction
        </button>
      </div>
    </div>
    """
  end
end
