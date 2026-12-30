defmodule AuctionHouseWeb.AuctionLive.IndexTest do
  use AuctionHouseWeb.AuctionLiveCase

  defp titles(view) do
    view
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query("#auctions h2")
    |> Enum.map(&(&1 |> LazyHTML.text() |> String.trim()))
  end

  test "shows live auctions, ending soonest first, and follows changes" do
    live_auction(title: "Ends second", duration_seconds: 600)
    {:ok, view, _html} = live(browser(nil), ~p"/")

    %{auction: first} = live_auction(title: "Ends first", duration_seconds: 60)
    %{auction: third, seller: seller} = live_auction(title: "Ends third", duration_seconds: 900)
    {:ok, _} = Auctions.create_auction(seller, %{title: "Hidden draft"} |> Map.merge(prices()))
    assert titles(view) == ["Ends first", "Ends second", "Ends third"]
    assert render(view) =~ "Demo: no real payments"

    [bidder] = scopes(1)
    {:ok, _} = bid(bidder, first, 2_345)
    card = view |> element("#auction-#{first.id}") |> render()
    assert card =~ "€23.45"
    assert card =~ "1 bid"

    close(first)
    :ok = Auctions.cancel_auction(seller, third.id)
    assert titles(view) == ["Ends second"]
  end

  test "an extended auction moves behind those that now end earlier" do
    %{auction: first} = live_auction(title: "Extended", duration_seconds: 60)
    live_auction(title: "Next", duration_seconds: 70)
    {:ok, view, _html} = live(browser(nil), ~p"/")
    [bidder] = scopes(1)
    TestClock.set(at(55))
    {:ok, _} = bid(bidder, first, 1_000)
    assert titles(view) == ["Next", "Extended"]
  end

  test "shows 24 per page and tolerates any page number" do
    for i <- 1..25, do: live_auction(title: "Item #{i}", duration_seconds: 60 + i)

    {:ok, view, _html} = live(browser(nil), ~p"/")
    assert length(titles(view)) == 24
    view |> element("a", "Next") |> render_click()
    assert_patch(view, ~p"/?page=2")
    assert titles(view) == ["Item 25"]

    for {page, count} <- [
          {"0", 24},
          {"-5", 24},
          {"abc", 24},
          {"99999999999999999999999", 1}
        ] do
      {:ok, view, _html} = live(browser(nil), ~p"/?page=#{page}")
      assert length(titles(view)) == count
    end

    assert {:ok, _view, _html} = live(browser(nil), "/?page[]=1")
  end

  defp prices, do: %{start_price: 1_000, increment: 100, duration_seconds: 60}
end
