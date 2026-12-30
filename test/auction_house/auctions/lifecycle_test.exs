defmodule AuctionHouse.Auctions.LifecycleTest do
  use AuctionHouse.AuctionCase, async: false

  @attrs %{title: "Vintage camera", start_price: 1_000, increment: 100, duration_seconds: 60}

  setup do
    [seller, other] = scopes(2)
    {:ok, draft} = Auctions.create_auction(seller, @attrs)
    %{seller: seller, other: other, draft: draft}
  end

  test "only the seller edits, and only drafts", %{seller: seller, other: other, draft: draft} do
    assert Auctions.update_auction(other, draft.id, %{title: "Mine"}) == {:error, :not_seller}
    assert {:ok, %{title: "Lens"}} = Auctions.update_auction(seller, draft.id, %{title: "Lens"})
    assert {:error, %Ecto.Changeset{}} = Auctions.update_auction(seller, draft.id, %{title: ""})

    {:ok, _} = Auctions.publish_auction(seller, draft.id)
    assert Auctions.update_auction(seller, draft.id, %{title: "New"}) == {:error, :not_draft}
    assert reload(draft).title == "Lens"
  end

  test "publishing starts a process and is announced", context do
    %{seller: seller, other: other, draft: %{id: id} = draft} = context
    :ok = Auctions.subscribe_list()

    assert Auctions.publish_auction(other, id) == {:error, :not_seller}
    assert bid(other, draft, 1_000) == {:error, :auction_ended}
    assert {:ok, %{status: :live}} = Auctions.publish_auction(seller, id)
    assert reload(draft).ends_at == at(60)
    assert is_pid(Server.whereis(id))
    assert_receive {:auction_listed, :published, %{auction_id: ^id, status: :live}}
    assert Auctions.publish_auction(seller, id) == {:error, :not_draft}
  end

  test "a draft is cancelled directly", %{seller: seller, other: other, draft: draft} do
    assert Auctions.cancel_auction(other, draft.id) == {:error, :not_seller}
    assert Auctions.cancel_auction(seller, draft.id) == :ok
    assert reload(draft).status == :cancelled
    assert Auctions.cancel_auction(seller, draft.id) == {:error, :auction_ended}
  end

  test "a live auction is cancelled only without bids", context do
    %{seller: seller, other: other, draft: draft} = context
    {:ok, _} = Auctions.publish_auction(seller, draft.id)
    ref = Process.monitor(server!(draft))
    :ok = Auctions.subscribe(draft.id)

    assert Auctions.cancel_auction(other, draft.id) == {:error, :not_seller}
    assert Auctions.cancel_auction(seller, draft.id) == :ok
    assert_receive {:auction_updated, %{status: :cancelled, version: 1}}
    assert_receive {:DOWN, ^ref, :process, _pid, :normal}
    assert reload(draft).status == :cancelled
    assert bid(other, draft, 1_000) == {:error, :auction_ended}

    %{auction: auction, seller: seller} = live_auction()
    {:ok, _} = bid(other, auction, 1_000)
    assert Auctions.cancel_auction(seller, auction.id) == {:error, :has_bids}
    assert reload(auction).status == :live
  end

  test "cancelling and bidding at the same moment: exactly one succeeds" do
    for _round <- 1..10 do
      %{auction: auction, seller: seller} = live_auction()
      [bidder] = scopes(1)

      [cancelled, bid] =
        run_together([
          fn -> Auctions.cancel_auction(seller, auction.id) end,
          fn -> bid_until_known(bidder, auction, 1_000) end
        ])

      case cancelled do
        :ok ->
          assert bid == {:error, :auction_ended}
          assert {%{status: :cancelled}, []} = assert_stored(auction, [])

        {:error, :has_bids} ->
          assert {:ok, bid} = bid
          assert {%{status: :live}, [_]} = assert_stored(auction, [bid])
      end
    end
  end

  describe "the reconciler" do
    test "starts live auctions without a process and leaves others alone" do
      %{auction: missing} = live_auction()
      stop_auctions()
      %{auction: running} = live_auction()
      %{auction: closed} = live_auction()
      close(closed)
      TestClock.set(at(0))
      pid = server!(running)

      reconciler = start_supervised!(Reconciler)
      # Answered only after the first round.
      :sys.get_state(reconciler)

      assert is_pid(Server.whereis(missing.id))
      assert server!(running) == pid
      assert Server.whereis(closed.id) == nil
    end

    test "repeats", %{seller: seller, draft: draft} do
      start_supervised!({Reconciler, interval: 10})
      {:ok, _} = Auctions.publish_auction(seller, draft.id)
      stop_auctions()
      TestClock.set(at(59))
      :ok = Auctions.subscribe(draft.id)

      # Loading with a second left grants 30 seconds and announces it.
      assert_receive {:auction_updated, %{ends_at: ends_at, version: 1}}, 2_000
      assert ends_at == at(89)
      assert reload(draft).ends_at == at(89)
    end
  end
end
