defmodule AuctionHouse.Auctions.LimitsTest do
  use AuctionHouse.AuctionCase, async: false

  test "a user can attempt five bids per second, over all auctions" do
    Application.put_env(:auction_house, :bids_per_second, 5)
    on_exit(fn -> Application.put_env(:auction_house, :bids_per_second, :infinity) end)
    [%{auction: one}, %{auction: two}] = [live_auction(), live_auction()]
    [bidder, other] = scopes(2)

    # In separate processes, like separate tabs.
    results =
      run_together(for i <- 1..8, do: fn -> bid(bidder, Enum.at([one, two], rem(i, 2)), 1) end)

    assert Enum.count(results, &(&1 == {:error, {:too_low, 1_000}})) == 5
    assert Enum.count(results, &(&1 == {:error, :rate_limited})) == 3
    assert {:ok, _} = bid(other, one, 1_000)

    TestClock.set(at(1))
    assert {:ok, _} = bid(bidder, two, 1_000)
  end

  test "a user can have twenty live auctions, even when publishing them at once" do
    [seller] = scopes(1)
    attrs = %{title: "Lens", start_price: 1_000, increment: 100, duration_seconds: 60}

    drafts =
      for _ <- 1..23 do
        {:ok, draft} = Auctions.create_auction(seller, attrs)
        draft
      end

    results = run_together(for d <- drafts, do: fn -> Auctions.publish_auction(seller, d.id) end)
    published = for {:ok, auction} <- results, do: auction
    assert length(published) == 20
    assert Enum.count(results, &(&1 == {:error, :too_many_live})) == 3

    close(hd(published))
    TestClock.set(at(0))
    waiting = Enum.find(drafts, &(reload(&1).status == :draft))
    assert {:ok, _} = Auctions.publish_auction(seller, waiting.id)
  end
end
