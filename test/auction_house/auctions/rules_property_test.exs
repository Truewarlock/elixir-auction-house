defmodule AuctionHouse.Auctions.RulesPropertyTest do
  use ExUnit.Case, async: true
  use ExUnitProperties

  import AuctionHouse.AuctionInvariants

  alias AuctionHouse.Auctions.{Auction, Rules}

  @start ~U[2030-01-01 12:00:00.000000Z]
  @bidders ~w(seller a b c)

  # Amounts are relative to the minimum at that moment, so that sequences reach
  # deep into an auction instead of failing on random numbers.
  defp amount do
    frequency([
      {5, constant({:minimum_plus, 0})},
      {3, map(integer(1..5_000), &{:minimum_plus, &1})},
      {2, map(integer(1..500), &{:minimum_plus, -&1})},
      {1, map(member_of([-1, 0, 100_000_001]), &{:exactly, &1})}
    ])
  end

  defp step do
    frequency([
      {8, tuple({constant(:bid), member_of(@bidders), amount(), integer(0..20_000)})},
      {1, tuple({constant(:retry), integer(0..50), member_of([0, 1]), integer(0..20_000)})}
    ])
  end

  defp new_auction(start_price, increment, duration) do
    draft = %Auction{
      seller_id: "seller",
      start_price: start_price,
      increment: increment,
      duration_seconds: duration
    }

    {:ok, changes} = Rules.publish(draft, "seller", @start)
    struct!(draft, changes)
  end

  defp run_step({:bid, bidder, amount, wait}, state) do
    amount =
      case amount do
        {:minimum_plus, offset} -> Rules.minimum_bid(state.auction) + offset
        {:exactly, amount} -> amount
      end

    attempt = %{bidder_id: bidder, amount: amount, request_id: make_ref()}
    submit(attempt, nil, %{state | now: DateTime.add(state.now, wait, :millisecond)})
  end

  defp run_step({:retry, _, _, _}, %{bids: []} = state), do: state

  defp run_step({:retry, index, offset, wait}, state) do
    original = Enum.at(state.bids, rem(index, length(state.bids)))
    attempt = %{original | amount: original.amount + offset}
    now = DateTime.add(state.now, wait, :millisecond)

    expected = if offset == 0, do: {:duplicate, original}, else: {:error, :request_conflict}
    assert Rules.check_bid(state.auction, attempt, original, now) == expected
    %{state | now: now}
  end

  defp submit(attempt, existing, %{auction: before} = state) do
    case Rules.check_bid(before, attempt, existing, state.now) do
      {:ok, changes} ->
        auction = struct!(before, changes)
        assert auction.version == before.version + 1
        assert DateTime.before?(state.now, before.ends_at)
        assert DateTime.diff(auction.ends_at, state.now, :microsecond) >= 30_000_000
        refute DateTime.before?(auction.ends_at, before.ends_at)
        assert attempt.bidder_id != "seller"

        bid = Map.put(attempt, :auction_version, auction.version)
        %{state | auction: auction, bids: [bid | state.bids]}

      {:error, _reason} ->
        state
    end
  end

  property "random bid sequences keep invariants 1 to 4" do
    accepted = :counters.new(1, [])

    check all(
            start_price <- integer(100..10_000),
            increment <- integer(100..1_000),
            duration <- integer(60..600),
            steps <- list_of(step(), max_length: 60),
            max_runs: 1_000
          ) do
      state = %{auction: new_auction(start_price, increment, duration), bids: [], now: @start}

      final =
        Enum.reduce(steps, state, fn step, state ->
          state = run_step(step, state)
          assert_invariants(state.auction, state.bids)
          state
        end)

      :counters.add(accepted, 1, length(final.bids))
    end

    # Guards against a generator that never gets a bid accepted.
    assert :counters.get(accepted, 1) > 1_000
  end
end
