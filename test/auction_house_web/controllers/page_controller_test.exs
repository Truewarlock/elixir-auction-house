defmodule AuctionHouseWeb.PageControllerTest do
  use AuctionHouseWeb.ConnCase

  test "GET /", %{conn: conn} do
    conn = get(conn, ~p"/")
    assert html_response(conn, 200) =~ "Peace of mind from prototype to production"
  end

  test "the content security policy forbids inline scripts", %{conn: conn} do
    conn = get(conn, ~p"/")
    assert [csp] = get_resp_header(conn, "content-security-policy")
    assert csp =~ "default-src 'self';"
    refute csp =~ "unsafe-inline"
    refute html_response(conn, 200) =~ ~r/<script(?![^>]*\bsrc=)/
  end
end
