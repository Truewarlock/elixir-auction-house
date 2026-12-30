defmodule AuctionHouseWeb.AuctionLive.FormTest do
  use AuctionHouseWeb.AuctionLiveCase

  @fields %{
    title: "Vintage camera",
    description: "Works.",
    start_price: "12,50",
    increment: "2",
    duration: "90",
    duration_unit: "minutes"
  }

  setup do
    [seller, other] = scopes(2)
    %{seller: seller, other: other}
  end

  defp create(seller) do
    {:ok, view, _html} = live(browser(seller), ~p"/auctions/new")
    view |> form("#auction-form", auction: @fields) |> render_submit()
    {path, _flash} = assert_redirect(view)
    "/auctions/" <> id = path
    Repo.get!(Auction, id)
  end

  test "creates a draft of the logged-in user", %{seller: seller} do
    draft = create(seller)
    assert %{status: :draft, start_price: 1_250, increment: 200} = draft
    assert draft.duration_seconds == 5_400
    assert draft.seller_id == seller.user.id
  end

  test "ignores fields that are not on the form", %{seller: seller, other: other} do
    {:ok, view, _html} = live(browser(seller), ~p"/auctions/new")

    forged =
      for {key, value} <- @fields, into: %{} do
        {Atom.to_string(key), value}
      end
      |> Map.merge(%{"seller_id" => other.user.id, "status" => "live", "current_price" => "1"})

    render_hook(view, "save", %{"auction" => forged})
    assert [auction] = Repo.all(Auction)
    assert %{status: :draft, current_price: nil} = auction
    assert auction.seller_id == seller.user.id
  end

  test "shows errors in euros and keeps the text as typed", %{seller: seller} do
    {:ok, view, _html} = live(browser(seller), ~p"/auctions/new")

    html =
      view
      |> form("#auction-form",
        auction: %{@fields | title: "ab", start_price: "0,50", increment: "+500", duration: "8d"}
      )
      |> render_change()

    assert html =~ "should be at least 3 character(s)"
    assert html =~ "must be between €1.00 and €1,000,000.00"
    assert html =~ "is invalid"
    assert has_element?(view, "#auction_start_price[value='0,50']")

    assert view
           |> form("#auction-form", auction: %{@fields | duration: "8", duration_unit: "days"})
           |> render_submit() =~ "must be between 1 minute and 7 days"

    assert Repo.all(Auction) == []
  end

  test "edits a draft", %{seller: seller} do
    draft = create(seller)
    {:ok, view, _html} = live(browser(seller), ~p"/auctions/#{draft.id}/edit")
    assert has_element?(view, "#auction_start_price[value='12.50']")
    assert has_element?(view, "#auction_duration[value='90']")

    view |> form("#auction-form", auction: %{title: "Better title"}) |> render_submit()
    assert_redirect(view, ~p"/auctions/#{draft.id}")
    assert %{title: "Better title", start_price: 1_250} = reload(draft)
  end

  test "nobody else can edit it", %{seller: seller, other: other} do
    draft = create(seller)
    assert_error_sent 404, fn -> get(browser(other), ~p"/auctions/#{draft.id}/edit") end
    assert redirected_to(get(browser(nil), ~p"/auctions/#{draft.id}/edit")) == ~p"/users/log-in"
  end

  test "a published auction can't be edited, even from an open form", %{seller: seller} do
    draft = create(seller)
    {:ok, view, _html} = live(browser(seller), ~p"/auctions/#{draft.id}/edit")
    {:ok, _} = Auctions.publish_auction(seller, draft.id)

    assert view |> form("#auction-form", auction: %{title: "Too late"}) |> render_submit() =~
             "can no longer be edited"

    assert reload(draft).title == "Vintage camera"

    assert {:error, {:live_redirect, %{to: to}}} =
             live(browser(seller), ~p"/auctions/#{draft.id}/edit")

    assert to == ~p"/auctions/#{draft.id}"
  end
end
