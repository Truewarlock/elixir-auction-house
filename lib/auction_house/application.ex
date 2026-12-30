defmodule AuctionHouse.Application do
  # See https://elixir.hexdocs.pm/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    children = [
      AuctionHouseWeb.Telemetry,
      AuctionHouse.Repo,
      {DNSCluster, query: Application.get_env(:auction_house, :dns_cluster_query) || :ignore},
      {Phoenix.PubSub, name: AuctionHouse.PubSub},
      AuctionHouseWeb.Presence,
      AuctionHouse.Auctions.RateLimiter,
      AuctionHouse.Auctions.Registry,
      {DynamicSupervisor, name: AuctionHouse.Auctions.DynamicSupervisor}
    ]

    # See https://elixir.hexdocs.pm/Supervisor.html
    # for other strategies and supported options
    opts = [strategy: :one_for_one, name: AuctionHouse.Supervisor]
    # The endpoint comes last, so that requests find everything else running.
    Supervisor.start_link(children ++ reconciler() ++ [AuctionHouseWeb.Endpoint], opts)
  end

  # Tests start the reconciler only where they need it.
  defp reconciler do
    if Application.get_env(:auction_house, :start_reconciler, true),
      do: [AuctionHouse.Auctions.Reconciler],
      else: []
  end

  # Tell Phoenix to update the endpoint configuration
  # whenever the application is updated.
  @impl true
  def config_change(changed, _new, removed) do
    AuctionHouseWeb.Endpoint.config_change(changed, removed)
    :ok
  end
end
