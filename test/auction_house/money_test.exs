defmodule AuctionHouse.MoneyTest do
  use ExUnit.Case, async: true

  alias AuctionHouse.Money

  doctest Money

  test "parse/1 accepts up to two decimals after a point or comma" do
    for {text, amount} <- [
          {"12", 1_200},
          {"12.5", 1_250},
          {"12,50", 1_250},
          {"0.05", 5},
          {" 7 ", 700},
          {"007", 700}
        ],
        do: assert(Money.parse(text) == {:ok, amount})
  end

  test "parse/1 rejects everything else" do
    for text <-
          ~w(12.505 1.000 1,234.50 -5 +5 .5 5. 1e3 0x1 €5 ١٢ 1234567890123) ++
            ["", " ", "1 2", "12\n5", nil, 12, 1.5, %{}, <<255>>],
        do: assert(Money.parse(text) == :error, inspect(text))
  end

  test "format/1" do
    for {amount, text} <- [
          {0, "€0.00"},
          {5, "€0.05"},
          {99_999, "€999.99"},
          {100_000, "€1,000.00"}
        ],
        do: assert(Money.format(amount) == text)
  end
end
