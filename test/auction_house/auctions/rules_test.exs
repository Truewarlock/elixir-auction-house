defmodule AuctionHouse.Auctions.RulesTest do
  use ExUnit.Case, async: true

  alias AuctionHouse.Auctions.{Auction, Rules}

  @now ~U[2030-01-01 12:00:00.000000Z]
  @max 100_000_000

  defp at(amount, unit \\ :second), do: DateTime.add(@now, amount, unit)

  defp live(attrs \\ %{}) do
    struct!(
      %Auction{
        seller_id: "seller",
        status: :live,
        start_price: 1_000,
        increment: 100,
        duration_seconds: 3_600,
        ends_at: at(3_600)
      },
      attrs
    )
  end

  defp led(attrs \\ %{}) do
    struct!(
      live(%{current_price: 2_000, leader_id: "leader", bid_count: 3, version: 5}),
      attrs
    )
  end

  defp bid(auction, attrs \\ %{}, existing \\ nil) do
    attempt = Map.merge(%{bidder_id: "bidder", amount: 5_000, request_id: "request"}, attrs)
    Rules.check_bid(auction, attempt, existing, @now)
  end

  describe "minimum_bid/1" do
    test "is the start price without bids, then the price plus the increment" do
      assert Rules.minimum_bid(live()) == 1_000
      assert Rules.minimum_bid(led()) == 2_100
    end
  end

  describe "check_bid/4 errors" do
    test "1: a repeated request returns the original, or conflicts on another amount" do
      existing = %{amount: 5_000, bidder_id: "bidder"}
      assert bid(led(), %{amount: 5_000}, existing) == {:duplicate, existing}
      assert bid(led(), %{amount: 5_001}, existing) == {:error, :request_conflict}
    end

    test "2: the auction must be live" do
      for status <- [:draft, :closed, :cancelled] do
        assert bid(live(%{status: status})) == {:error, :auction_ended}
      end

      assert bid(live(%{status: :draft, ends_at: nil})) == {:error, :auction_ended}
    end

    test "2: the end is exclusive, to the microsecond" do
      assert {:ok, _} = bid(live(%{ends_at: at(1, :microsecond)}))
      assert bid(live(%{ends_at: @now})) == {:error, :auction_ended}
      assert bid(live(%{ends_at: at(-1, :microsecond)})) == {:error, :auction_ended}
    end

    test "3: the seller cannot bid" do
      assert bid(live(), %{bidder_id: "seller"}) == {:error, :own_auction}
    end

    test "4: the leader cannot bid" do
      assert bid(led(), %{bidder_id: "leader"}) == {:error, :already_leading}
    end

    test "5: the amount must be a positive integer up to the limit" do
      for amount <- [-1, 0, @max + 1, 5_000.0, "5000", nil] do
        assert bid(live(), %{amount: amount}) == {:error, :invalid_amount}
      end

      assert {:ok, %{current_price: @max}} = bid(live(), %{amount: @max})
      assert bid(live(), %{amount: 1}) == {:error, {:too_low, 1_000}}
    end

    test "6: the amount must reach the minimum, to the cent" do
      assert bid(live(), %{amount: 999}) == {:error, {:too_low, 1_000}}
      assert {:ok, %{current_price: 1_000}} = bid(live(), %{amount: 1_000})
      assert bid(led(), %{amount: 2_099}) == {:error, {:too_low, 2_100}}
      assert {:ok, %{current_price: 2_100}} = bid(led(), %{amount: 2_100})
    end

    test "near the limit no further bid is possible" do
      auction = led(%{current_price: @max})
      assert bid(auction, %{amount: @max}) == {:error, {:too_low, @max + 100}}
      assert bid(auction, %{amount: @max + 100}) == {:error, :invalid_amount}
    end
  end

  test "check_bid/4 returns the first failure when several apply" do
    # Everything is wrong at first; each step repairs only the check just reported.
    # Seller and leader are the same person here, which only a test can arrange.
    everything = led(%{status: :closed, seller_id: "bidder", leader_id: "bidder"})
    not_ended = %{everything | status: :live}
    not_seller = %{not_ended | seller_id: "seller"}
    not_leader = %{not_seller | leader_id: "leader"}
    existing = %{amount: 7, bidder_id: "bidder"}

    assert bid(everything, %{amount: 0}, existing) == {:error, :request_conflict}
    assert bid(everything, %{amount: 7}, existing) == {:duplicate, existing}
    assert bid(everything, %{amount: 0}) == {:error, :auction_ended}
    assert bid(not_ended, %{amount: 0}) == {:error, :own_auction}
    assert bid(not_seller, %{amount: 0}) == {:error, :already_leading}
    assert bid(not_leader, %{amount: 0}) == {:error, :invalid_amount}
    assert bid(not_leader, %{amount: 1}) == {:error, {:too_low, 2_100}}
  end

  describe "check_bid/4 changes" do
    test "contain the new price, leader, count, end and version" do
      assert bid(led()) ==
               {:ok,
                %{
                  current_price: 5_000,
                  leader_id: "bidder",
                  bid_count: 4,
                  ends_at: at(3_600),
                  version: 6
                }}
    end

    test "extend the end only with less than 30 seconds left" do
      for {left, expected} <- [
            {at(1, :microsecond), at(30)},
            {at(29_999_999, :microsecond), at(30)},
            {at(30), at(30)},
            {at(30_000_001, :microsecond), at(30_000_001, :microsecond)}
          ] do
        assert {:ok, %{ends_at: ^expected}} = bid(live(%{ends_at: left}))
      end
    end
  end

  describe "seller actions" do
    test "only the seller edits, and only drafts" do
      assert Rules.check_edit(live(%{status: :draft}), "seller") == :ok
      assert Rules.check_edit(live(%{status: :draft}), "other") == {:error, :not_seller}
      assert Rules.check_edit(live(), "other") == {:error, :not_seller}

      for status <- [:live, :closed, :cancelled] do
        assert Rules.check_edit(live(%{status: status}), "seller") == {:error, :not_draft}
      end
    end

    test "publishing starts the full duration" do
      draft = live(%{status: :draft, ends_at: nil})

      assert Rules.publish(draft, "seller", @now) ==
               {:ok, %{status: :live, ends_at: at(3_600)}}

      assert Rules.publish(draft, "other", @now) == {:error, :not_seller}

      for status <- [:live, :closed, :cancelled] do
        assert Rules.publish(live(%{status: status}), "seller", @now) == {:error, :not_draft}
      end
    end

    test "cancelling needs a draft, or a running auction without bids" do
      assert Rules.cancel(live(%{status: :draft, ends_at: nil}), "seller", @now) ==
               {:ok, %{status: :cancelled}}

      assert Rules.cancel(live(%{version: 2}), "seller", @now) ==
               {:ok, %{status: :cancelled, version: 3}}

      assert Rules.cancel(live(), "other", @now) == {:error, :not_seller}
      assert Rules.cancel(led(), "seller", @now) == {:error, :has_bids}
      assert Rules.cancel(live(%{ends_at: @now}), "seller", @now) == {:error, :auction_ended}

      for status <- [:closed, :cancelled] do
        assert Rules.cancel(live(%{status: status}), "seller", @now) == {:error, :auction_ended}
      end
    end
  end

  describe "close/2" do
    test "closes exactly at the end, not before" do
      assert Rules.close(led(%{ends_at: @now}), @now) ==
               {:ok, %{status: :closed, closed_at: @now, version: 6}}

      assert Rules.close(led(%{ends_at: at(1, :microsecond)}), @now) == {:error, :not_due}

      for status <- [:draft, :closed, :cancelled] do
        assert Rules.close(live(%{status: status, ends_at: @now}), @now) == {:error, :not_live}
      end
    end
  end

  describe "recover/2" do
    test "grants 30 seconds when less is left or the end has passed" do
      for ends_at <- [at(-3_600), @now, at(29_999_999, :microsecond)] do
        assert Rules.recover(led(%{ends_at: ends_at}), @now) ==
                 {:ok, %{ends_at: at(30), version: 6}}
      end
    end

    test "changes nothing with 30 seconds or more, or when not live" do
      assert Rules.recover(led(%{ends_at: at(30)}), @now) == :unchanged
      assert Rules.recover(led(), @now) == :unchanged
      assert Rules.recover(led(%{status: :closed, ends_at: @now}), @now) == :unchanged
    end
  end

  test "result/1" do
    assert Rules.result(led(%{status: :closed})) == {:won, "leader"}
    assert Rules.result(live(%{status: :closed})) == :unsold
    assert Rules.result(led()) == :not_closed
    assert Rules.result(live(%{status: :cancelled})) == :not_closed
  end
end
