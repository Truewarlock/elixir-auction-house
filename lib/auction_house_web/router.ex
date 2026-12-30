defmodule AuctionHouseWeb.Router do
  use AuctionHouseWeb, :router

  import AuctionHouseWeb.UserAuth

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {AuctionHouseWeb.Layouts, :root}
    plug :protect_from_forgery

    plug :put_secure_browser_headers, %{
      "content-security-policy" =>
        "default-src 'self'; img-src 'self' data:; object-src 'none'; base-uri 'self'; form-action 'self'; frame-ancestors 'self'"
    }

    plug :fetch_current_scope_for_user
    plug :put_guest_id
  end

  scope "/", AuctionHouseWeb do
    get "/health", HealthController, :show
  end

  scope "/", AuctionHouseWeb do
    pipe_through :browser

    get "/help", PageController, :help
  end

  # Enable LiveDashboard and Swoosh mailbox preview in development
  if Application.compile_env(:auction_house, :dev_routes) do
    # If you want to use the LiveDashboard in production, you should put
    # it behind authentication and allow only admins to access it.
    # If your application does not have an admins-only section yet,
    # you can use Plug.BasicAuth to set up some basic authentication
    # as long as you are also using SSL (which you should anyway).
    import Phoenix.LiveDashboard.Router

    # The dashboard and mailbox use inline scripts and styles.
    pipeline :dev_tools do
      plug :put_secure_browser_headers, %{
        "content-security-policy" =>
          "default-src 'self' 'unsafe-inline'; img-src 'self' data:; frame-ancestors 'self'"
      }
    end

    scope "/dev" do
      pipe_through [:browser, :dev_tools]

      live_dashboard "/dashboard", metrics: AuctionHouseWeb.Telemetry
      forward "/mailbox", Plug.Swoosh.MailboxPreview
    end
  end

  ## Authentication routes

  scope "/", AuctionHouseWeb do
    pipe_through [:browser, :require_authenticated_user]

    live_session :require_authenticated_user,
      on_mount: [{AuctionHouseWeb.UserAuth, :require_authenticated}] do
      live "/auctions/new", AuctionLive.Form, :new
      live "/auctions/:id/edit", AuctionLive.Form, :edit
      live "/me/auctions", MeLive.Auctions
      live "/me/bids", MeLive.Bids
      live "/users/settings", UserLive.Settings, :edit
      live "/users/settings/confirm-email/:token", UserLive.Settings, :confirm_email
    end

    post "/users/update-password", UserSessionController, :update_password
  end

  scope "/", AuctionHouseWeb do
    pipe_through [:browser]

    live_session :current_user,
      on_mount: [{AuctionHouseWeb.UserAuth, :mount_current_scope}] do
      live "/", AuctionLive.Index
      live "/auctions/:id", AuctionLive.Show
      live "/users/register", UserLive.Registration, :new
      live "/users/log-in", UserLive.Login, :new
      live "/users/log-in/:token", UserLive.Confirmation, :new
    end

    post "/users/log-in", UserSessionController, :create
    delete "/users/log-out", UserSessionController, :delete
  end
end
