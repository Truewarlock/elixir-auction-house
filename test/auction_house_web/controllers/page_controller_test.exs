defmodule AuctionHouseWeb.PageControllerTest do
  use AuctionHouseWeb.ConnCase

  test "GET /help explains the bid time", %{conn: conn} do
    html = conn |> get(~p"/help") |> html_response(200)
    assert html =~ "when our server handles it, not when you clicked"
    assert html =~ "Demo: no real payments"
  end

  test "the content security policy forbids inline scripts", %{conn: conn} do
    conn = get(conn, ~p"/")
    assert [csp] = get_resp_header(conn, "content-security-policy")
    assert csp =~ "default-src 'self';"
    refute csp =~ "unsafe-inline"
    refute html_response(conn, 200) =~ ~r/<script(?![^>]*\bsrc=)/
  end
end
