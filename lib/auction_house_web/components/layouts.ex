defmodule AuctionHouseWeb.Layouts do
  @moduledoc """
  This module holds layouts and related functionality
  used by your application.
  """
  use AuctionHouseWeb, :html

  # Embed all files in layouts/* within this module.
  # The default root.html.heex file contains the HTML
  # skeleton of your application, namely HTML headers
  # and other static content.
  embed_templates "layouts/*"

  @doc """
  Renders your app layout.

  This function is typically invoked from every template,
  and it often contains your application menu, sidebar,
  or similar.

  ## Examples

      <Layouts.app flash={@flash}>
        <h1>Content</h1>
      </Layouts.app>

  """
  attr :flash, :map, required: true, doc: "the map of flash messages"

  attr :wide, :boolean, default: false, doc: "whether the page uses the full width"

  attr :current_scope, :map,
    default: nil,
    doc: "the current [scope](https://phoenix.hexdocs.pm/scopes.html)"

  slot :inner_block, required: true

  def app(assigns) do
    ~H"""
    <a
      href="#main"
      class="sr-only focus:not-sr-only focus:absolute focus:z-50 focus:bg-base-100 focus:p-3"
    >
      Skip to content
    </a>
    <header class="border-b border-base-300 px-4 py-3 sm:px-6">
      <div class="mx-auto flex max-w-6xl flex-wrap items-center gap-x-6 gap-y-2">
        <.link navigate={~p"/"} class="font-serif text-xl">Auction House</.link>
        <nav aria-label="Main" class="grow">
          <ul class="flex flex-wrap gap-x-4 gap-y-1">
            <%= if @current_scope do %>
              <li><.link navigate={~p"/me/bids"} class="link-hover">My bids</.link></li>
              <li><.link navigate={~p"/me/auctions"} class="link-hover">My auctions</.link></li>
            <% end %>
            <li><.link href={~p"/help"} class="link-hover">Help</.link></li>
          </ul>
        </nav>
        <nav aria-label="Account">
          <ul class="flex flex-wrap items-center gap-x-4 gap-y-1">
            <%= if @current_scope do %>
              <li class="wrap-anywhere text-sm text-base-content/75">{@current_scope.user.email}</li>
              <li><.link href={~p"/users/settings"} class="link-hover">Settings</.link></li>
              <li>
                <.link href={~p"/users/log-out"} method="delete" class="link-hover">Log out</.link>
              </li>
            <% else %>
              <li><.link href={~p"/users/register"} class="link-hover">Register</.link></li>
              <li><.link href={~p"/users/log-in"} class="link-hover">Log in</.link></li>
            <% end %>
          </ul>
        </nav>
      </div>
    </header>

    <main id="main" tabindex="-1" class="px-4 py-8 outline-none sm:px-6 sm:py-12">
      <div class={["mx-auto space-y-6", if(@wide, do: "max-w-6xl", else: "max-w-2xl")]}>
        {render_slot(@inner_block)}
      </div>
    </main>

    <footer class="border-t border-base-300 px-4 py-6 sm:px-6">
      <div class="mx-auto flex max-w-6xl flex-wrap items-center justify-between gap-4 text-sm">
        <p>Demo: no real payments</p>
        <.theme_toggle />
      </div>
    </footer>

    <.flash_group flash={@flash} />
    """
  end

  @doc """
  Shows the flash group with standard titles and content.

  ## Examples

      <.flash_group flash={@flash} />
  """
  attr :flash, :map, required: true, doc: "the map of flash messages"
  attr :id, :string, default: "flash-group", doc: "the optional id of flash container"

  def flash_group(assigns) do
    ~H"""
    <div id={@id} aria-live="polite">
      <.flash kind={:info} flash={@flash} />
      <.flash kind={:error} flash={@flash} />

      <.flash
        id="client-error"
        kind={:error}
        title={gettext("We can't find the internet")}
        phx-disconnected={
          show(".phx-client-error #client-error")
          |> JS.remove_attribute("hidden", to: ".phx-client-error #client-error")
        }
        phx-connected={hide("#client-error") |> JS.set_attribute({"hidden", ""})}
        hidden
      >
        {gettext("Attempting to reconnect")}
        <.icon name="hero-arrow-path" class="ml-1 size-3 motion-safe:animate-spin" />
      </.flash>

      <.flash
        id="server-error"
        kind={:error}
        title={gettext("Something went wrong!")}
        phx-disconnected={
          show(".phx-server-error #server-error")
          |> JS.remove_attribute("hidden", to: ".phx-server-error #server-error")
        }
        phx-connected={hide("#server-error") |> JS.set_attribute({"hidden", ""})}
        hidden
      >
        {gettext("Attempting to reconnect")}
        <.icon name="hero-arrow-path" class="ml-1 size-3 motion-safe:animate-spin" />
      </.flash>
    </div>
    """
  end

  @doc """
  Provides dark vs light theme toggle based on themes defined in app.css.

  See <head> in root.html.heex which applies the theme before page load.
  """
  def theme_toggle(assigns) do
    ~H"""
    <div class="card relative flex flex-row items-center border-2 border-base-300 bg-base-300 rounded-full">
      <div class="absolute w-1/3 h-full rounded-full border-1 border-base-200 bg-base-100 brightness-200 left-0 [[data-theme=light]_&]:left-1/3 [[data-theme=dark]_&]:left-2/3 [[data-theme-source=system]_&]:!left-0 transition-[left]" />

      <button
        type="button"
        aria-label="Use the system theme"
        class="flex p-2 cursor-pointer w-1/3"
        phx-click={JS.dispatch("phx:set-theme")}
        data-phx-theme="system"
      >
        <.icon name="hero-computer-desktop-micro" class="size-4 opacity-75 hover:opacity-100" />
      </button>

      <button
        type="button"
        aria-label="Use the light theme"
        class="flex p-2 cursor-pointer w-1/3"
        phx-click={JS.dispatch("phx:set-theme")}
        data-phx-theme="light"
      >
        <.icon name="hero-sun-micro" class="size-4 opacity-75 hover:opacity-100" />
      </button>

      <button
        type="button"
        aria-label="Use the dark theme"
        class="flex p-2 cursor-pointer w-1/3"
        phx-click={JS.dispatch("phx:set-theme")}
        data-phx-theme="dark"
      >
        <.icon name="hero-moon-micro" class="size-4 opacity-75 hover:opacity-100" />
      </button>
    </div>
    """
  end
end
