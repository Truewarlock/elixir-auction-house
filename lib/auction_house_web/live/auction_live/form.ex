defmodule AuctionHouseWeb.AuctionLive.Form do
  @moduledoc "Creates or edits a draft."

  use AuctionHouseWeb, :live_view

  alias AuctionHouse.Auctions
  alias AuctionHouse.Auctions.Auction
  alias AuctionHouse.Money
  alias AuctionHouseWeb.{AuctionComponents, NotFoundError}

  # Form fields and the attributes whose errors they show.
  @error_fields %{duration_seconds: :duration}

  @impl true
  def mount(params, _session, socket), do: mount_form(socket.assigns.live_action, params, socket)

  defp mount_form(:new, _params, socket) do
    fields = %{"increment" => "1.00", "duration" => "1", "duration_unit" => "days"}

    {:ok,
     socket |> assign(page_title: "Sell an item", auction: %Auction{}) |> assign_form(fields, [])}
  end

  defp mount_form(:edit, %{"id" => id}, socket) do
    case Auctions.get_draft(socket.assigns.current_scope, id) do
      {:ok, auction} ->
        {:ok,
         socket
         |> assign(page_title: "Edit draft", auction: auction)
         |> assign_form(to_fields(auction), [])}

      {:error, :not_draft} ->
        {:ok,
         socket
         |> put_flash(:error, "Only drafts can be edited.")
         |> push_navigate(to: ~p"/auctions/#{id}")}

      {:error, :not_found} ->
        raise NotFoundError
    end
  end

  @impl true
  def handle_event("validate", %{"auction" => fields}, socket) when is_map(fields) do
    changeset = Auctions.change_auction(socket.assigns.auction, to_attrs(fields))
    {:noreply, assign_form(socket, fields, changeset.errors)}
  end

  def handle_event("save", %{"auction" => fields}, socket) when is_map(fields) do
    case save(socket, to_attrs(fields)) do
      {:ok, auction} ->
        {:noreply,
         socket
         |> put_flash(:info, "Draft saved. Publish it when you are ready.")
         |> push_navigate(to: ~p"/auctions/#{auction.id}")}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign_form(socket, fields, changeset.errors)}

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, "This auction can no longer be edited.")}
    end
  end

  defp save(%{assigns: %{live_action: :new, current_scope: scope}}, attrs),
    do: Auctions.create_auction(scope, attrs)

  defp save(%{assigns: %{auction: auction, current_scope: scope}}, attrs),
    do: Auctions.update_auction(scope, auction.id, attrs)

  # The fields keep the text as typed. Only the errors come from the changeset.
  defp assign_form(socket, fields, errors) do
    errors = for {field, error} <- errors, do: {Map.get(@error_fields, field, field), error}
    assign(socket, form: to_form(fields, as: :auction, errors: errors))
  end

  defp to_fields(auction) do
    {duration, unit} = AuctionComponents.duration(auction.duration_seconds)

    %{
      "title" => auction.title,
      "description" => auction.description,
      "start_price" => Money.to_input(auction.start_price),
      "increment" => Money.to_input(auction.increment),
      "duration" => duration,
      "duration_unit" => unit
    }
  end

  defp to_attrs(fields) do
    %{
      "title" => fields["title"],
      "description" => fields["description"],
      "start_price" => cents(fields["start_price"]),
      "increment" => cents(fields["increment"]),
      "duration_seconds" => seconds(fields["duration"], fields["duration_unit"])
    }
  end

  # Text that is not a number makes the changeset report "is invalid". The original
  # text can't be used, because it might be valid as a number of cents.
  defp cents(text) when text in [nil, ""], do: nil

  defp cents(text) do
    case Money.parse(text) do
      {:ok, amount} -> amount
      :error -> "invalid"
    end
  end

  defp seconds(text, _unit) when text in [nil, ""], do: nil

  defp seconds(text, unit) do
    with true <- is_binary(text) and byte_size(text) <= 9,
         {number, ""} <- Integer.parse(String.trim(text)),
         {_unit, size} <- List.keyfind(AuctionComponents.units(), unit, 0) do
      number * size
    else
      _invalid -> "invalid"
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope}>
      <h1 class="font-serif text-3xl">{@page_title}</h1>
      <p class="text-base-content/75">
        This saves a draft that only you can see. The auction starts when you publish it.
      </p>
      <.form for={@form} id="auction-form" phx-change="validate" phx-submit="save" class="space-y-2">
        <.input field={@form[:title]} label="Title" maxlength="100" required />
        <.input field={@form[:description]} type="textarea" label="Description" rows="6" />
        <div class="grid gap-x-4 sm:grid-cols-2">
          <.input
            field={@form[:start_price]}
            label="Starting price, in euros"
            inputmode="decimal"
            required
          />
          <.input
            field={@form[:increment]}
            label="Minimum raise, in euros"
            inputmode="decimal"
            required
          />
          <.input field={@form[:duration]} label="Runs for" inputmode="numeric" required />
          <.input
            field={@form[:duration_unit]}
            type="select"
            label="Unit"
            options={[Seconds: "seconds", Minutes: "minutes", Hours: "hours", Days: "days"]}
          />
        </div>
        <.button variant="primary" phx-disable-with="Saving…">Save draft</.button>
      </.form>
    </Layouts.app>
    """
  end
end
