defmodule CRCWeb.Lab.NewLive do
  @moduledoc """
  Reception: register the rolls a customer leaves (or that the lab owner collects
  at the customer's home). Produces the unique bag code.
  """
  use CRCWeb, :live_view

  import CRCWeb.LabComponents

  alias CRC.{CRM, Lab}
  alias CRC.Lab.Roll

  @blank_roll %{
    "format" => "35mm",
    "film_label" => "",
    "service_id" => "",
    "custom_price" => "",
    "extra_ids" => []
  }

  @impl true
  def mount(_params, _session, socket) do
    services = Lab.list_services(only_active: true)

    {:ok,
     socket
     |> assign(:page_title, "Recibir rollos")
     |> assign(:services, services)
     |> assign(:index, Map.new(services, &{&1.id, &1}))
     |> assign(:base_services, Enum.filter(services, &(&1.kind == "service")))
     |> assign(:extra_services, Enum.filter(services, &(&1.kind == "extra")))
     |> assign(:formats, Roll.formats())
     |> assign(:customer, nil)
     |> assign(:email, "")
     |> assign(:origin, "mostrador")
     |> assign(:pickup_address, "")
     |> assign(:notes, "")
     |> assign(:rolls, [@blank_roll])
     |> assign(:errors, [])}
  end

  @impl true
  def handle_info({:customer_selected, customer}, socket) do
    {:noreply, socket |> assign(:customer, customer) |> assign(:email, customer.email || "")}
  end

  @impl true
  def handle_event("change", params, socket) do
    {:noreply, apply_params(socket, params)}
  end

  def handle_event("add_roll", _params, socket) do
    # Repeat the previous roll's service: most bags hold rolls with the same job.
    last = List.last(socket.assigns.rolls) || @blank_roll
    {:noreply, assign(socket, :rolls, socket.assigns.rolls ++ [%{last | "film_label" => ""}])}
  end

  def handle_event("remove_roll", %{"index" => i}, socket) do
    rolls = List.delete_at(socket.assigns.rolls, String.to_integer(i))
    {:noreply, assign(socket, :rolls, if(rolls == [], do: [@blank_roll], else: rolls))}
  end

  def handle_event("clear_customer", _params, socket) do
    {:noreply, socket |> assign(:customer, nil) |> assign(:email, "")}
  end

  def handle_event("save", params, socket) do
    socket = apply_params(socket, params)
    %{customer: customer, email: email, current_user: user} = socket.assigns

    cond do
      is_nil(customer) ->
        {:noreply, assign(socket, :errors, ["Elige o registra al cliente primero."])}

      blank?(customer.email) and blank?(email) ->
        {:noreply,
         assign(socket, :errors, [
           "Pide el correo del cliente: ahí le avisaremos cómo va su revelado."
         ])}

      true ->
        with {:ok, customer} <- ensure_email(customer, email),
             {:ok, order} <-
               Lab.create_order(user, order_attrs(socket, customer), socket.assigns.rolls) do
          {:noreply,
           socket
           |> put_flash(:info, "Listo. Escribe #{order.code} en la bolsa.")
           |> push_navigate(to: "/laboratorio/#{order.id}")}
        else
          {:error, %Ecto.Changeset{} = cs} ->
            {:noreply, assign(socket, :errors, flatten_errors(cs))}

          {:error, _} ->
            {:noreply, assign(socket, :errors, ["No se pudo guardar. Intenta de nuevo."])}
        end
    end
  end

  defp apply_params(socket, params) do
    rolls =
      case params["rolls"] do
        %{} = by_index ->
          by_index
          |> Enum.sort_by(fn {i, _} -> String.to_integer(i) end)
          |> Enum.map(fn {_, r} -> Map.merge(@blank_roll, r) end)

        _ ->
          socket.assigns.rolls
      end

    socket
    |> assign(:rolls, rolls)
    |> assign(:origin, params["origin"] || socket.assigns.origin)
    |> assign(:pickup_address, params["pickup_address"] || socket.assigns.pickup_address)
    |> assign(:notes, params["notes"] || socket.assigns.notes)
    |> assign(:email, params["email"] || socket.assigns.email)
    |> assign(:errors, [])
  end

  defp order_attrs(socket, customer) do
    a = socket.assigns

    %{
      "customer_id" => customer.id,
      "origin" => a.origin,
      "pickup_address" => a.pickup_address,
      "notes" => a.notes
    }
  end

  defp ensure_email(customer, email) do
    if blank?(customer.email),
      do: CRM.update_customer(customer, %{email: email}),
      else: {:ok, customer}
  end

  defp blank?(v), do: v in [nil, ""] or String.trim(v) == ""

  defp flatten_errors(changeset) do
    changeset
    |> Ecto.Changeset.traverse_errors(fn {msg, opts} ->
      Regex.replace(~r"%{(\w+)}", msg, fn _, key ->
        opts |> Keyword.get(String.to_existing_atom(key), key) |> to_string()
      end)
    end)
    |> Enum.flat_map(fn {_field, msgs} -> List.flatten(msgs) end)
  end

  defp line_price(roll, index) do
    case Lab.price_roll(roll, index) do
      {:ok, total} -> money(total)
      {:error, _} -> nil
    end
  end

  defp order_total(rolls, index) do
    rolls
    |> Enum.flat_map(fn r ->
      case Lab.price_roll(r, index) do
        {:ok, total} -> [total]
        _ -> []
      end
    end)
    |> Enum.reduce(Decimal.new(0), &Decimal.add/2)
  end

  defp quote_only?(roll, index) do
    case Map.get(index, to_int(roll["service_id"])) do
      %{needs_quote: true} -> true
      _ -> false
    end
  end

  defp to_int(v) do
    case Integer.parse(to_string(v)) do
      {i, ""} -> i
      _ -> nil
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="max-w-2xl mx-auto space-y-4 pb-24">
      <h1 class="text-xl font-bold text-base-content">Recibir rollos</h1>

      <%!-- Step 1 — customer. Outside the main form: the search component has its own inputs. --%>
      <.panel class="p-4 space-y-3">
        <h2 class="font-semibold text-base-content">1. ¿De quién son?</h2>

        <div
          :if={@customer}
          class="flex items-center justify-between gap-3 rounded-xl bg-base-200 p-3"
        >
          <div class="min-w-0">
            <p class="font-medium truncate">{@customer.name}</p>
            <p class="text-sm text-base-content/70">{@customer.phone}</p>
          </div>
          <button type="button" phx-click="clear_customer" class="btn btn-ghost h-11 min-h-11">
            Cambiar
          </button>
        </div>

        <.live_component
          :if={is_nil(@customer)}
          module={CRCWeb.Waiter.CustomerSearchComponent}
          id="lab-customer"
          current_user={@current_user}
        />
      </.panel>

      <form id="lab-order-form" phx-change="change" phx-submit="save" class="space-y-4">
        <.panel class="p-4 space-y-3">
          <h2 class="font-semibold text-base-content">2. ¿Cómo llegaron?</h2>

          <div class="grid grid-cols-1 sm:grid-cols-2 gap-2">
            <label class={choice_class(@origin == "mostrador")}>
              <input
                type="radio"
                name="origin"
                value="mostrador"
                checked={@origin == "mostrador"}
                class="radio radio-primary radio-sm"
              />
              <span>
                <span class="block font-medium">Los dejó en CRC</span>
                <span class="block text-sm text-base-content/70">Quedan en el café esperando a Miguel</span>
              </span>
            </label>
            <label class={choice_class(@origin == "domicilio")}>
              <input
                type="radio"
                name="origin"
                value="domicilio"
                checked={@origin == "domicilio"}
                class="radio radio-primary radio-sm"
              />
              <span>
                <span class="block font-medium">Recolección a domicilio</span>
                <span class="block text-sm text-base-content/70">Miguel los recogió en su casa</span>
              </span>
            </label>
          </div>

          <label :if={@origin == "domicilio"} class="form-control w-full">
            <span class="label-text text-sm font-medium mb-1">Dirección de recolección</span>
            <input
              type="text"
              name="pickup_address"
              value={@pickup_address}
              class="input input-bordered h-11 w-full"
              autocomplete="off"
            />
          </label>
        </.panel>

        <.panel class="p-4 space-y-4">
          <h2 class="font-semibold text-base-content">3. Rollos y servicio</h2>

          <div
            :for={{roll, i} <- Enum.with_index(@rolls)}
            class="rounded-xl border border-base-300 p-3 space-y-3"
          >
            <div class="flex items-center justify-between">
              <p class="font-medium">Rollo {i + 1}</p>
              <button
                :if={length(@rolls) > 1}
                type="button"
                phx-click="remove_roll"
                phx-value-index={i}
                class="btn btn-ghost btn-sm h-11 min-h-11 text-error"
                aria-label={"Quitar rollo #{i + 1}"}
              >
                <.icon name="hero-trash" class="size-4" /> Quitar
              </button>
            </div>

            <div class="grid grid-cols-1 sm:grid-cols-2 gap-3">
              <label class="form-control w-full">
                <span class="label-text text-sm font-medium mb-1">Formato</span>
                <select name={"rolls[#{i}][format]"} class="select select-bordered h-11 w-full">
                  <option :for={f <- @formats} value={f} selected={roll["format"] == f}>{f}</option>
                </select>
              </label>
              <label class="form-control w-full">
                <span class="label-text text-sm font-medium mb-1">Película (opcional)</span>
                <input
                  type="text"
                  name={"rolls[#{i}][film_label]"}
                  value={roll["film_label"]}
                  placeholder="Ej. Kodak Gold 200"
                  class="input input-bordered h-11 w-full"
                  autocomplete="off"
                />
              </label>
            </div>

            <label class="form-control w-full">
              <span class="label-text text-sm font-medium mb-1">Servicio</span>
              <select name={"rolls[#{i}][service_id]"} class="select select-bordered h-11 w-full">
                <option value="">Elige un servicio…</option>
                <option
                  :for={s <- @base_services}
                  value={s.id}
                  selected={to_string(s.id) == roll["service_id"]}
                >
                  {s.name}{if s.price, do: " — #{money(s.price)}", else: " — a cotizar"}
                </option>
              </select>
            </label>

            <label :if={quote_only?(roll, @index)} class="form-control w-full">
              <span class="label-text text-sm font-medium mb-1">Precio cotizado (MXN)</span>
              <input
                type="number"
                inputmode="decimal"
                min="0"
                step="1"
                name={"rolls[#{i}][custom_price]"}
                value={roll["custom_price"]}
                class="input input-bordered h-11 w-full"
              />
            </label>

            <fieldset :if={@extra_services != []} class="space-y-1">
              <legend class="label-text text-sm font-medium mb-1">Extras</legend>
              <label
                :for={e <- @extra_services}
                class="flex items-center gap-3 min-h-11 px-3 rounded-lg hover:bg-base-200 cursor-pointer"
              >
                <input
                  type="checkbox"
                  name={"rolls[#{i}][extra_ids][]"}
                  value={e.id}
                  checked={to_string(e.id) in List.wrap(roll["extra_ids"])}
                  class="checkbox checkbox-primary checkbox-sm"
                />
                <span class="flex-1">{e.name}</span>
                <span class="text-sm text-base-content/70 tabular-nums">+{money(e.price)}</span>
              </label>
            </fieldset>

            <p :if={line_price(roll, @index)} class="text-right text-sm text-base-content/70">
              Este rollo:
              <span class="font-semibold text-base-content tabular-nums">{line_price(roll, @index)}</span>
            </p>
          </div>

          <button type="button" phx-click="add_roll" class="btn btn-outline h-11 min-h-11 w-full">
            <.icon name="hero-plus" class="size-5" /> Agregar otro rollo
          </button>
        </.panel>

        <.panel class="p-4 space-y-3">
          <h2 class="font-semibold text-base-content">4. Contacto y notas</h2>

          <label :if={@customer && blank?(@customer.email)} class="form-control w-full">
            <span class="label-text text-sm font-medium mb-1">Correo del cliente</span>
            <input
              type="email"
              name="email"
              value={@email}
              placeholder="nombre@correo.com"
              class="input input-bordered h-11 w-full"
              autocomplete="off"
            />
            <span class="block text-xs text-base-content/70 mt-1">
              Ahí le avisaremos cómo va su revelado.
            </span>
          </label>
          <p :if={@customer && !blank?(@customer.email)} class="text-sm text-base-content/70">
            Avisos a <span class="font-medium text-base-content">{@customer.email}</span>
          </p>

          <label class="form-control w-full mt-3">
            <span class="label-text text-sm font-medium mb-1">Notas para Miguel (opcional)</span>
            <textarea
              name="notes"
              rows="2"
              maxlength="500"
              class="textarea textarea-bordered w-full"
              placeholder="Ej. Un rollo está vencido, subexponer un paso"
            >{@notes}</textarea>
          </label>
        </.panel>

        <div
          :if={@errors != []}
          role="alert"
          class="rounded-xl border border-error/40 bg-error/10 p-3 text-sm text-error space-y-1"
        >
          <p :for={e <- @errors}>{e}</p>
        </div>

        <div class="fixed bottom-0 inset-x-0 z-10 bg-base-100/95 backdrop-blur border-t border-base-300 p-3 sm:static sm:bg-transparent sm:backdrop-blur-none sm:border-0 sm:p-0">
          <div class="max-w-2xl mx-auto flex items-center gap-3">
            <div class="flex-1">
              <p class="text-xs text-base-content/70">Total al recoger</p>
              <p class="text-xl font-bold tabular-nums">{money(order_total(@rolls, @index))}</p>
            </div>
            <button
              type="submit"
              phx-disable-with="Guardando…"
              class="btn btn-primary h-12 min-h-12 px-6 flex-1 sm:flex-none"
            >
              Registrar y generar código
            </button>
          </div>
        </div>
      </form>
    </div>
    """
  end

  defp choice_class(selected) do
    [
      "flex items-start gap-3 rounded-xl border p-3 cursor-pointer min-h-11 transition-colors",
      if(selected,
        do: "border-primary bg-primary/5",
        else: "border-base-300 hover:border-primary/40"
      )
    ]
  end
end
