# Demo data: 20 live auctions ending at different times, and three users.
#
#     mix run priv/repo/seeds.exs
#
# Does nothing if there are users already. The password is public, so never run this
# on a server that others can reach.

alias AuctionHouse.Accounts.{Scope, User}
alias AuctionHouse.Auctions
alias AuctionHouse.Repo

# One line per bid and query would hide the message at the end.
Logger.configure(level: :warning)

password = "demo-password"
minute = 60
hour = 60 * minute
day = 24 * hour

# Title, starting price and minimum raise in cents, duration, bids above the minimum.
items = [
  {"Leica M3 rangefinder camera, 1957", 45_000, 1_000, 10 * minute, [0, 2_500, 0]},
  {"Walnut writing desk", 12_000, 500, 20 * minute, [0]},
  {"Brass ship's compass", 8_000, 500, 30 * minute, [0, 0]},
  {"First edition travel atlas", 6_000, 250, 45 * minute, []},
  {"Hand-knotted wool rug", 25_000, 1_000, hour, [5_000]},
  {"Portable typewriter in its case", 4_500, 250, 2 * hour, [0, 1_000]},
  {"Set of six bistro chairs", 9_000, 500, 3 * hour, []},
  {"Art deco table lamp", 7_500, 500, 5 * hour, [0]},
  {"Acoustic guitar, 1974", 18_000, 1_000, 8 * hour, [0, 0, 2_000]},
  {"Enamel coffee pot", 1_500, 100, 12 * hour, []},
  {"Mechanical wall clock", 11_000, 500, 18 * hour, [0]},
  {"Box of jazz records", 3_000, 200, day, [0, 400]},
  {"Leather travel trunk", 8_500, 500, day + 6 * hour, []},
  {"Botanical prints, set of four", 5_000, 250, 2 * day, [0]},
  {"Cast iron garden bench", 14_000, 1_000, 2 * day + 12 * hour, []},
  {"Vintage racing bicycle", 32_000, 1_000, 3 * day, [0, 0]},
  {"Porcelain tea set", 4_000, 200, 4 * day, []},
  {"Telescope with wooden tripod", 21_000, 1_000, 5 * day, [1_500]},
  {"Pocket watch, silver case", 16_000, 500, 6 * day, []},
  {"Oak library ladder", 13_000, 500, 7 * day, [0]}
]

create_user = fn name ->
  %User{}
  |> User.email_changeset(%{email: "#{name}@example.com"})
  |> Repo.insert!()
  |> User.password_changeset(%{password: password})
  |> Repo.update!()
  |> User.confirm_changeset()
  |> Repo.update!()
  |> Scope.for_user()
end

if Repo.exists?(User) do
  IO.puts("There are users already, so no demo data was added.")
else
  [seller, anna, ben] = Enum.map(["seller", "anna", "ben"], create_user)

  for {title, start_price, increment, duration, raises} <- items do
    {:ok, draft} =
      Auctions.create_auction(seller, %{
        title: title,
        description: "In good condition for its age.\nDemo item: nothing is really for sale.",
        start_price: start_price,
        increment: increment,
        duration_seconds: duration
      })

    {:ok, auction} = Auctions.publish_auction(seller, draft.id)

    Enum.reduce(Enum.zip(raises, Stream.cycle([anna, ben])), start_price, fn {raise, bidder},
                                                                             minimum ->
      {:ok, bid} =
        Auctions.place_bid(bidder, auction.id, minimum + raise, Ecto.UUID.generate())

      # Stays below the limit of five bids per second.
      Process.sleep(250)
      bid.amount + increment
    end)
  end

  IO.puts("""
  Added 20 live auctions. Log in as seller@example.com, anna@example.com or
  ben@example.com with the password "#{password}".
  """)
end
