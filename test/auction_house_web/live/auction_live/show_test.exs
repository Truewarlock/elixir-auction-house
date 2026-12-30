defmodule AuctionHouseWeb.AuctionLive.ShowTest do
  use AuctionHouseWeb.AuctionLiveCase

  alias AuctionHouse.KillPoints

  defp open(scope, auction) do
    {:ok, view, _html} = live(browser(scope), ~p"/auctions/#{auction.id}")
    view
  end

  defp bid_minimum(view) do
    view |> element("#bid-minimum") |> render_click()
    render_async(view)
  end

  defp text(view, selector), do: view |> element(selector) |> render()

  describe "two users on one auction" do
    setup do
      %{auction: auction, seller: seller} = live_auction()
      [first, second] = scopes(2)

      %{
        auction: auction,
        seller: seller,
        first: first,
        second: second,
        a: open(first, auction),
        b: open(second, auction)
      }
    end

    test "see each other's bids at once, and who is outbid", %{a: a, b: b, auction: auction} do
      assert text(a, "#price") =~ "Starting price"
      assert bid_minimum(a) =~ "Your bid of €10.00 was accepted."

      for view <- [a, b], do: assert(text(view, "#price") =~ "€10.00")
      assert text(a, "#standing") =~ "Leading"
      refute has_element?(b, "#standing")
      assert text(a, "#bids") =~ "You"
      assert text(b, "#bids") =~ "Bidder 1"
      assert text(b, "#announcement") =~ "The price is now €10.00."
      assert has_element?(a, "#bidding fieldset[disabled]")

      assert text(b, "#bid-minimum") =~ "Bid €11.00"
      bid_minimum(b)

      for view <- [a, b], do: assert(text(view, "#price") =~ "€11.00")
      assert text(a, "#standing") =~ "Outbid"
      assert text(a, "#announcement") =~ "You have been outbid. The price is now €11.00."
      assert text(b, "#standing") =~ "Leading"
      assert text(a, "#bids") =~ "Bidder 2"
      assert %{bid_count: 2} = reload(auction)
    end

    test "both see an extension", %{a: a, b: b, auction: auction} do
      TestClock.set(at(3_595))
      bid_minimum(a)
      ends_at = DateTime.to_unix(at(3_625), :millisecond)
      now = DateTime.to_unix(at(3_595), :millisecond)
      assert reload(auction).ends_at == at(3_625)

      for view <- [a, b],
          do:
            assert(
              has_element?(
                view,
                "#countdown[data-ends-at='#{ends_at}'][data-server-now='#{now}']"
              )
            )
    end

    test "closing shows who won and lost", %{a: a, b: b, auction: auction, seller: seller} do
      guest = open(nil, auction)
      owner = open(seller, auction)
      bid_minimum(a)
      bid_minimum(b)
      close(auction)

      assert text(a, "#standing") =~ "Lost"
      assert text(b, "#standing") =~ "Won"
      assert text(b, "#announcement") =~ "The auction has ended. You won."
      assert text(guest, "#result") =~ "It sold for €11.00."
      assert text(owner, "#result") =~ "It sold for €11.00."
      for view <- [a, b, guest], do: refute(has_element?(view, "#bid-minimum"))
    end

    test "keep what they typed when the price changes", %{a: a, b: b} do
      b |> element("#bid-form") |> render_change(%{amount: "15,5"})
      bid_minimum(a)

      assert has_element?(b, "#bid-amount[value='15,5']")
      assert text(b, "#bid-form") =~ "at least €11.00"

      b |> element("#bid-form") |> render_submit(%{amount: "15,5"})
      assert render_async(b) =~ "Your bid of €15.50 was accepted."
      refute has_element?(b, "#bid-amount[value='15,5']")
      assert text(a, "#price") =~ "€15.50"
    end

    test "learn why a bid was not accepted", %{a: a, b: b} do
      assert a |> element("#bid-form") |> render_submit(%{amount: "12.505"}) =~
               "Enter an amount in euros"

      a |> element("#bid-form") |> render_submit(%{amount: "9.99"})
      assert render_async(a) =~ "the minimum bid is now €10.00."

      # The same old amount, after someone else's bid.
      bid_minimum(b)
      render_hook(a, "bid", %{"amount" => "10.00"})
      assert render_async(a) =~ "the minimum bid is now €11.00."
    end

    test "never receive each other's ID or email", context do
      %{a: a, b: b, first: first, second: second, seller: seller, auction: auction} = context
      bid_minimum(a)
      bid_minimum(b)

      pages = [
        {first, [second, seller], ~p"/auctions/#{auction.id}"},
        {second, [first, seller], ~p"/auctions/#{auction.id}"},
        {seller, [first, second], ~p"/auctions/#{auction.id}"},
        {nil, [first, second, seller], ~p"/auctions/#{auction.id}"},
        {first, [second, seller], ~p"/"},
        {first, [second, seller], ~p"/me/bids"},
        {seller, [first, second], ~p"/me/auctions"}
      ]

      live_html = [{first, [second, seller], render(a)}, {second, [first, seller], render(b)}]

      loaded =
        for {viewer, others, path} <- pages do
          conn = get(browser(viewer), path)
          static = html_response(conn, 200)
          {:ok, _view, connected} = live(conn)
          {viewer, others, static <> connected}
        end

      for {_viewer, others, html} <- live_html ++ loaded, %{user: other} <- others do
        assert html =~ "Vintage camera"
        refute html =~ other.id
        refute html =~ other.email
      end
    end
  end

  test "buttons wait for the live connection, or a click would be lost" do
    %{auction: auction, seller: seller} = live_auction()
    [bidder] = scopes(1)

    for {viewer, button} <- [{bidder, "#bidding fieldset"}, {seller, "#cancel"}] do
      conn = get(browser(viewer), ~p"/auctions/#{auction.id}")
      page = conn |> html_response(200) |> LazyHTML.from_document()
      assert [_] = page |> LazyHTML.query(button <> "[disabled]") |> Enum.to_list()

      {:ok, view, _html} = live(conn)
      assert has_element?(view, button <> ":not([disabled])")
    end
  end

  test "an unknown outcome is checked with the same request, and stored once" do
    %{auction: auction} = live_auction()
    [bidder] = scopes(1)
    view = open(bidder, auction)

    KillPoints.arm(auction.id, :after_commit)
    assert bid_minimum(view) =~ "Checking your bid"
    assert has_element?(view, "#bidding fieldset[disabled]")

    wait_until(fn -> render_async(view) =~ "Your bid of €10.00 was accepted." end)
    assert {_auction, [_]} = assert_stored(auction, [])
    assert text(view, "#standing") =~ "Leading"
  end

  test "a second click while a bid is being sent is ignored" do
    %{auction: auction} = live_auction()
    [bidder] = scopes(1)
    view = open(bidder, auction)
    pid = server!(auction)
    :sys.suspend(pid)
    render_hook(view, "bid", %{"amount" => "10"})
    assert render_hook(view, "bid", %{"amount" => "20"}) =~ "Sending your bid"
    :sys.resume(pid)

    assert render_async(view) =~ "Your bid of €10.00 was accepted."
    assert {_auction, [%{amount: 1_000}]} = assert_stored(auction, [])
  end

  describe "missed and repeated updates" do
    setup do
      %{auction: auction} = live_auction()
      [first, second] = scopes(2)
      %{auction: auction, first: first, second: second, view: open(nil, auction)}
    end

    test "an old one is ignored", %{auction: auction, first: first, view: view} do
      :ok = Auctions.subscribe(auction.id)
      {:ok, _} = bid(first, auction, 5_000)
      assert_receive {:auction_updated, snapshot}
      assert text(view, "#price") =~ "€50.00"

      send(view.pid, {:auction_updated, %{snapshot | current_price: 1_000}})
      assert text(view, "#price") =~ "€50.00"
    end

    test "after a gap, everything is loaded again", context do
      %{auction: auction, first: first, second: second, view: view} = context
      # The page misses these two.

      :sys.replace_state(view.pid, fn state ->
        Phoenix.PubSub.unsubscribe(AuctionHouse.PubSub, "auction:" <> auction.id)
        state
      end)

      {:ok, _} = bid(first, auction, 1_000)
      {:ok, _} = bid(second, auction, 1_100)
      assert text(view, "#price") =~ "Starting price"

      :sys.replace_state(view.pid, fn state ->
        Phoenix.PubSub.subscribe(AuctionHouse.PubSub, "auction:" <> auction.id)
        state
      end)

      {:ok, _} = bid(first, auction, 1_200)
      html = text(view, "#bids")
      for amount <- ~w(€10.00 €11.00 €12.00), do: assert(html =~ amount)
      assert html =~ "Bidder 2"
    end
  end

  describe "viewers" do
    test "are counted once per user and once per guest session" do
      %{auction: auction} = live_auction()
      [user] = scopes(1)
      view = open(user, auction)
      assert text(view, "#viewers") =~ "1 person watching"

      open(user, auction)
      guest = get(browser(nil), ~p"/auctions/#{auction.id}")
      {:ok, first_tab, _html} = live(guest)
      {:ok, _second_tab, _html} = guest |> recycle() |> live(~p"/auctions/#{auction.id}")
      wait_until(fn -> text(view, "#viewers") =~ "2 people watching" end)

      other_guest = open(nil, auction)
      wait_until(fn -> text(view, "#viewers") =~ "3 people watching" end)
      GenServer.stop(other_guest.pid)
      wait_until(fn -> text(first_tab, "#viewers") =~ "2 people watching" end)
    end
  end

  describe "forged events" do
    setup do
      %{auction: auction, seller: seller} = live_auction()
      [other] = scopes(1)
      %{auction: auction, seller: seller, other: other}
    end

    test "bidding on your own auction", %{auction: auction, seller: seller} do
      view = open(seller, auction)
      refute has_element?(view, "#bidding")
      render_hook(view, "bid", %{"amount" => "10"})
      render_async(view)
      assert {%{bid_count: 0}, []} = assert_stored(auction, [])
    end

    test "sending another user's ID", %{auction: auction, seller: seller, other: other} do
      view = open(other, auction)

      forged = %{"user_id" => seller.user.id, "bidder_id" => seller.user.id, "amount" => "10"}
      render_hook(view, "bid", forged)
      render_async(view)
      assert {%{leader_id: leader_id}, [_]} = assert_stored(auction, [])
      assert leader_id == other.user.id
    end

    test "bidding as a guest", %{auction: auction} do
      view = open(nil, auction)

      assert {:error, {:live_redirect, %{to: "/users/log-in"}}} =
               render_hook(view, "bid", %{"amount" => "10"})

      assert reload(auction).bid_count == 0
    end

    test "nonsense amounts", %{auction: auction, other: other} do
      view = open(other, auction)

      for amount <- ["", "-10", "1e3", "NaN", 1_000, nil, %{"a" => "b"}, ["10"]] do
        assert render_hook(view, "bid", %{"amount" => amount}) =~ "Enter an amount in euros"
      end
    end

    test "publishing or cancelling someone else's auction", context do
      %{auction: auction, seller: seller, other: other} = context

      for viewer <- [other, nil], event <- ["publish", "cancel"] do
        assert auction |> then(&open(viewer, &1)) |> render_hook(event) =~ "can&#39;t be"
      end

      assert reload(auction).status == :live
      assert {:ok, _} = bid(other, auction, 1_000)

      assert seller |> open(auction) |> render_hook("cancel") =~
               "with bids can&#39;t be cancelled"
    end

    test "crashing an auction is impossible outside development", context do
      %{auction: auction, seller: seller} = context
      pid = server!(auction)
      view = open(seller, auction)
      refute has_element?(view, "#crash")
      refute function_exported?(Auctions, :crash_auction, 1)

      Process.flag(:trap_exit, true)
      assert {{:function_clause, _}, _} = catch_exit(render_hook(view, "crash"))
      assert server!(auction) == pid
    end
  end

  describe "a draft" do
    setup do
      [seller, other] = scopes(2)

      {:ok, draft} =
        Auctions.create_auction(seller, %{
          title: "Secret lens",
          description: "<script>alert(1)</script>\nSecond line",
          start_price: 1_000,
          increment: 100,
          duration_seconds: 5_400
        })

      %{seller: seller, other: other, draft: draft}
    end

    test "is only visible to its seller", %{seller: seller, other: other, draft: draft} do
      assert text(open(seller, draft), "#seller-actions") =~ "Only you can see this draft"

      for viewer <- [other, nil] do
        assert_error_sent 404, fn -> get(browser(viewer), ~p"/auctions/#{draft.id}") end
      end

      for id <- ["nonsense", Ecto.UUID.generate()] do
        assert_error_sent 404, fn -> get(browser(nil), ~p"/auctions/#{id}") end
      end

      # Cancelling an unpublished auction does not reveal it.
      :ok = Auctions.cancel_auction(seller, draft.id)
      assert_error_sent 404, fn -> get(browser(other), ~p"/auctions/#{draft.id}") end
    end

    test "is published from its page, also in other tabs", %{seller: seller, draft: draft} do
      other_tab = open(seller, draft)
      view = open(seller, draft)
      assert view |> element("#publish") |> render_click() =~ "Your auction is live."
      assert has_element?(view, "#countdown")
      assert has_element?(other_tab, "#countdown")
      refute has_element?(view, "#bidding")

      assert view |> element("#cancel") |> render_click() =~ "The auction is cancelled."
      assert text(other_tab, "#result") =~ "cancelled"
    end

    test "shows its description as plain text", %{seller: seller, draft: draft} do
      html = text(open(seller, draft), "#description")
      assert html =~ "&lt;script&gt;alert(1)&lt;/script&gt;"
      refute html =~ "<script>"
    end
  end
end
