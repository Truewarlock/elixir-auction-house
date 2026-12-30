defmodule AuctionHouse.Money do
  @moduledoc """
  Converts between text and an integer number of euro cents. Never uses floats.
  """

  @doc """
  Parses an amount in euros, such as `12`, `12.5` or `12,50`.

      iex> AuctionHouse.Money.parse("12,50")
      {:ok, 1250}
      iex> AuctionHouse.Money.parse("12.505")
      :error
  """
  @spec parse(term()) :: {:ok, non_neg_integer()} | :error
  def parse(text) when is_binary(text) do
    case Regex.run(~r/\A\s*([0-9]{1,12})(?:[.,]([0-9]{1,2}))?\s*\z/, text) do
      [_, euros] -> {:ok, String.to_integer(euros) * 100}
      [_, euros, cents] -> {:ok, String.to_integer(euros) * 100 + cents(cents)}
      nil -> :error
    end
  end

  def parse(_other), do: :error

  defp cents(<<digit::binary-size(1)>>), do: String.to_integer(digit) * 10
  defp cents(digits), do: String.to_integer(digits)

  @doc """
  Formats cents for display.

      iex> AuctionHouse.Money.format(123_456_789)
      "€1,234,567.89"
  """
  @spec format(non_neg_integer()) :: String.t()
  def format(amount) do
    euros =
      amount
      |> div(100)
      |> Integer.to_string()
      |> String.replace(~r/(?<=\d)(?=(\d{3})+\z)/, ",")

    "€#{euros}.#{two_digits(rem(amount, 100))}"
  end

  @doc """
  Formats cents as text that `parse/1` accepts.

      iex> AuctionHouse.Money.to_input(1250)
      "12.50"
  """
  @spec to_input(non_neg_integer()) :: String.t()
  def to_input(amount), do: "#{div(amount, 100)}.#{two_digits(rem(amount, 100))}"

  defp two_digits(number), do: number |> Integer.to_string() |> String.pad_leading(2, "0")
end
