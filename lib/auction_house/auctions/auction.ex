defmodule AuctionHouse.Auctions.Auction do
  @moduledoc """
  An item for sale. All money is an integer number of euro cents.
  """

  use Ecto.Schema
  import Ecto.Changeset

  alias AuctionHouse.Money

  alias AuctionHouse.Accounts.User
  alias AuctionHouse.Auctions.Bid

  @type t :: %__MODULE__{}

  @max_amount 100_000_000

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "auctions" do
    field :title, :string
    field :description, :string, default: ""
    field :status, Ecto.Enum, values: [:draft, :live, :closed, :cancelled], default: :draft
    field :start_price, :integer
    field :increment, :integer
    field :duration_seconds, :integer
    field :current_price, :integer
    field :bid_count, :integer, default: 0
    field :ends_at, :utc_datetime_usec
    field :closed_at, :utc_datetime_usec
    field :version, :integer, default: 0

    belongs_to :seller, User
    belongs_to :leader, User
    has_many :bids, Bid

    timestamps(type: :utc_datetime_usec)
  end

  @doc "The highest amount allowed anywhere, in cents."
  def max_amount, do: @max_amount

  @doc """
  Validates the fields a seller may edit on a draft.

  Everything else, including the seller, is set by trusted code and never cast.
  """
  def draft_changeset(auction, attrs) do
    auction
    |> cast(attrs, [:title, :description, :start_price, :increment, :duration_seconds],
      empty_values: [""]
    )
    |> update_change(:title, &trim/1)
    |> put_default_description()
    |> validate_required([:title, :start_price, :increment, :duration_seconds])
    |> validate_length(:title, min: 3, max: 100, count: :codepoints)
    |> validate_length(:description, max: 5_000, count: :codepoints)
    |> validate_price(:start_price)
    |> validate_price(:increment)
    |> validate_number(:duration_seconds,
      greater_than_or_equal_to: 60,
      less_than_or_equal_to: 604_800,
      message: "must be between 1 minute and 7 days"
    )
  end

  defp validate_price(changeset, field) do
    validate_number(changeset, field,
      greater_than_or_equal_to: 100,
      less_than_or_equal_to: @max_amount,
      message: "must be between #{Money.format(100)} and #{Money.format(@max_amount)}"
    )
  end

  defp trim(nil), do: nil
  defp trim(title), do: String.trim(title)

  # The column is NOT NULL, so clearing the field stores an empty string.
  defp put_default_description(changeset) do
    if get_field(changeset, :description) == nil,
      do: put_change(changeset, :description, ""),
      else: changeset
  end
end
