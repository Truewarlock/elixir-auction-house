defmodule AuctionHouseWeb.MeLiveTest do
  use AuctionHouseWeb.AuctionLiveCase

  test "both pages need a login" do
    for path <- [~p"/me/bids", ~p"/me/auctions", ~p"/auctions/new"],
        do: assert(redirected_to(get(browser(nil), path)) == ~p"/users/log-in")
  end

  test "my bids shows leading, outbid, won and lost, and follows changes" do
    [me, other] = scopes(2)
    %{auction: won} = live_auction(title: "First")
    %{auction: lost} = live_auction(title: "Second")
    %{auction: ignored} = live_auction(title: "Not mine")
    {:ok, _} = bid(other, ignored, 1_000)
    {:ok, view, html} = live(browser(me), ~p"/me/bids")
    assert html =~ "You haven&#39;t bid on anything yet."

    {:ok, _} = bid(me, won, 1_000)
    {:ok, _} = bid(me, lost, 1_000)
    assert view |> element("#my-bid-#{lost.id}") |> render() =~ "Leading"
    {:ok, _} = bid(other, lost, 2_000)
    row = view |> element("#my-bid-#{lost.id}") |> render()
    assert row =~ "Outbid"
    assert row =~ "Your highest bid €10.00"
    assert row =~ "€20.00"

    close(won)
    close(lost)
    assert view |> element("#my-bid-#{won.id}") |> render() =~ "Won"
    assert view |> element("#my-bid-#{lost.id}") |> render() =~ "Lost"
    refute render(view) =~ "Not mine"
  end

  test "my auctions groups by status and shows results" do
    [seller, bidder] = scopes(2)
    attrs = %{title: "Sold", start_price: 1_000, increment: 100, duration_seconds: 60}

    [sold, unsold, live, cancelled] =
      for title <- ~w(Sold Unsold Live Cancelled) do
        {:ok, draft} = Auctions.create_auction(seller, %{attrs | title: title})
        {:ok, auction} = Auctions.publish_auction(seller, draft.id)
        server!(auction)
        auction
      end

    {:ok, _} = Auctions.create_auction(seller, %{attrs | title: "Draft"})
    {:ok, view, _html} = live(browser(seller), ~p"/me/auctions")

    {:ok, _} = bid(bidder, sold, 1_500)
    {:ok, _} = bid(bidder, live, 1_200)
    :ok = Auctions.cancel_auction(seller, cancelled.id)
    close(sold)
    close(unsold)

    assert view |> element("#my-closed") |> render() =~ "Sold for €15.00"
    assert view |> element("#my-closed") |> render() =~ "Unsold"
    assert view |> element("#my-live") |> render() =~ "At €12.00"
    assert view |> element("#my-draft") |> render() =~ "Starts at €10.00"
    assert has_element?(view, "#my-cancelled a", "Cancelled")
  end
end
