defmodule AuctionHouseWeb.LoggingTest do
  use AuctionHouseWeb.ConnCase, async: false

  import AuctionHouse.AccountsFixtures

  import ExUnit.CaptureLog

  alias AuctionHouse.Accounts.Scope

  setup do
    level = Logger.level()
    Logger.configure(level: :debug)
    on_exit(fn -> Logger.configure(level: level) end)
  end

  # SQL logs include values, but only at the debug level, which production does not use.
  defp request_log(fun), do: capture_log([level: :info], fun)

  test "login and confirmation links are not logged", %{conn: conn} do
    log =
      request_log(fn ->
        get(conn, ~p"/users/log-in/secret-token")
        get(conn, ~p"/users/settings/confirm-email/secret-token")
        get(conn, ~p"/help")
      end)

    assert log =~ "/help"
    refute log =~ "secret-token"
  end

  test "emails, passwords and tokens are filtered from parameters" do
    filtered =
      Phoenix.Logger.filter_values(%{
        "user" => %{"email" => "a@example.com", "password" => "x", "token" => "x"},
        "_csrf_token" => "x"
      })

    assert filtered["user"] |> Map.values() |> Enum.uniq() == ["[FILTERED]"]
    assert filtered["_csrf_token"] == "[FILTERED]"
  end

  test "crash reports do not contain a user's email" do
    user = user_fixture()
    refute inspect(Scope.for_user(user)) =~ user.email
  end
end
