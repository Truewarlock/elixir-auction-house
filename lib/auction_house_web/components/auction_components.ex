defmodule AuctionHouseWeb.AuctionComponents do
  @moduledoc "Parts shared by the auction pages."

  use AuctionHouseWeb, :html

  alias AuctionHouse.Auctions
  alias AuctionHouse.Money

  @doc """
  A countdown run by the browser. It is only a display: the server decides when an
  auction ends. The browser's own clock is not trusted, so the server time is sent
  along with every change.

  `announcer` is the ID of a live region that is told at 60 and 10 seconds.
  """
  attr :id, :string, required: true
  attr :ends_at, DateTime, required: true
  attr :server_now, DateTime, required: true
  attr :announcer, :string, default: nil
  attr :class, :any, default: nil

  def countdown(assigns) do
    ~H"""
    <span
      id={@id}
      role="timer"
      phx-hook="Countdown"
      phx-update="ignore"
      data-ends-at={DateTime.to_unix(@ends_at, :millisecond)}
      data-server-now={DateTime.to_unix(@server_now, :millisecond)}
      data-announcer={@announcer}
      class={["tabular-nums", @class]}
    >until {time(@ends_at)}</span>
    """
  end

  @doc "Price and number of bids."
  attr :auction, :map, required: true

  def price(assigns) do
    ~H"""
    <span class="block text-sm text-base-content/75">
      {if @auction.current_price, do: "Current price", else: "Starting price"}
    </span>
    <span class="block text-2xl font-semibold tabular-nums">
      {Money.format(@auction.current_price || Auctions.minimum_bid(@auction))}
    </span>
    """
  end

  @doc "A user's standing or an auction's status, as an icon with text."
  attr :state, :atom, required: true
  attr :class, :any, default: nil

  def state_badge(assigns) do
    {icon, text, color} = badge(assigns.state)
    assigns = assign(assigns, icon: icon, text: text, color: color)

    ~H"""
    <span class={["badge gap-1 font-medium", @color, @class]}>
      <.icon name={@icon} class="size-4" />{@text}
    </span>
    """
  end

  defp badge(:leading), do: {"hero-arrow-trending-up-mini", "Leading", "badge-success"}
  defp badge(:outbid), do: {"hero-exclamation-triangle-mini", "Outbid", "badge-warning"}
  defp badge(:won), do: {"hero-trophy-mini", "Won", "badge-success"}
  defp badge(:lost), do: {"hero-x-circle-mini", "Lost", "badge-neutral"}
  defp badge(:draft), do: {"hero-pencil-mini", "Draft", "badge-neutral"}
  defp badge(:live), do: {"hero-clock-mini", "Live", "badge-success"}
  defp badge(:closed), do: {"hero-lock-closed-mini", "Ended", "badge-neutral"}
  defp badge(:cancelled), do: {"hero-no-symbol-mini", "Cancelled", "badge-neutral"}

  def bid_count(1), do: "1 bid"
  def bid_count(count), do: "#{count} bids"

  def time(datetime), do: Calendar.strftime(datetime, "%-d %b, %H:%M:%S UTC")

  @doc ~S(A duration in its largest exact unit, such as `{"3", "days"}`.)
  def duration(seconds) do
    {unit, size} = Enum.find(units(), fn {_unit, size} -> rem(seconds, size) == 0 end)
    {Integer.to_string(div(seconds, size)), unit}
  end

  def units, do: [{"days", 86_400}, {"hours", 3_600}, {"minutes", 60}, {"seconds", 1}]
end
