defmodule AuctionHouseWeb.HealthControllerTest do
  use AuctionHouseWeb.AuctionLiveCase

  test "GET /health follows the database" do
    assert build_conn() |> get(~p"/health") |> text_response(200) == "ok"

    :ok = Supervisor.terminate_child(AuctionHouse.Supervisor, Repo)
    assert build_conn() |> get(~p"/health") |> text_response(503) == "database unavailable"

    {:ok, _pid} = Supervisor.restart_child(AuctionHouse.Supervisor, Repo)
    wait_until(fn -> build_conn() |> get(~p"/health") |> Map.get(:status) == 200 end)
  end
end
