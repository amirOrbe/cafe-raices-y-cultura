defmodule CRCWeb.Customer.AccountLive do
  @moduledoc """
  A customer's own page: confirm the email, ask La Vera to collect rolls at their address,
  follow requests and see their bags. Everything shown belongs to the signed-in account's
  CRM customer; nothing is loaded by an id taken from the URL.
  """
  use CRCWeb, :live_view

  import CRCWeb.Layouts, only: [flash_group: 1]
  import CRCWeb.LabComponents

  alias CRC.{CRM, Lab}
  alias CRC.Lab.Requests
  alias CRC.Orders
  alias CRC.RateLimiter
  alias CRCWeb.Components.SiteComponents

  @resend_limit 3
  @resend_window :timer.hours(1)

  @impl true
  def mount(_params, _session, socket) do
    user = socket.assigns.current_user

    if connected?(socket) do
      Lab.subscribe()
      Requests.subscribe()
    end

    services = Lab.list_services(only_active: true)

    {:ok,
     socket
     |> assign(:page_title, "Mi cuenta")
     |> assign(:nav_open, false)
     |> assign(:user, user)
     |> assign(:services, Enum.filter(services, &(&1.kind == "service" and not &1.needs_quote)))
     |> assign(:extras, Enum.filter(services, &(&1.kind == "extra")))
     |> reset_form()
     |> load()}
  end

  defp reset_form(socket) do
    socket
    |> assign(:params, %{"rolls" => %{"0" => %{"format" => "35mm"}}})
    |> assign(:roll_keys, [0])
    |> assign(:errors, %{})
  end

  defp load(socket) do
    user = get_user(socket.assigns.user.id)

    case CRM.customer_for_user(user) do
      {:ok, customer} ->
        socket
        |> assign(:user, user)
        |> assign(:customer, customer)
        |> assign(:loyalty, CRM.loyalty_for_customer(customer.id))
        |> assign(:tickets, Orders.list_closed_for_customer(customer.id))
        |> assign(:requests, Requests.list_for_customer(customer.id))
        |> assign(:orders, Requests.orders_for_customer(customer.id))

      {:error, _} ->
        socket
        |> assign(:user, user)
        |> assign(:customer, nil)
        |> assign(:loyalty, nil)
        |> assign(:tickets, [])
        |> assign(:requests, [])
        |> assign(:orders, [])
    end
  end

  # Re-read the account so a confirmation done in another tab shows up.
  defp get_user(id), do: CRC.Accounts.get_user!(id)

  @impl true
  def handle_info({:lab_order_updated, _}, socket), do: {:noreply, load(socket)}
  def handle_info({:lab_request_updated, _}, socket), do: {:noreply, load(socket)}

  @impl true
  def handle_event("toggle_nav", _p, socket), do: {:noreply, update(socket, :nav_open, &(!&1))}
  def handle_event("close_nav", _p, socket), do: {:noreply, assign(socket, :nav_open, false)}

  def handle_event("resend_confirmation", _p, socket) do
    user = socket.assigns.user

    case RateLimiter.hit({:resend_confirmation, user.id}, @resend_limit, @resend_window) do
      :ok ->
        CRC.Accounts.resend_confirmation(user)

        {:noreply,
         put_flash(socket, :info, "Te mandamos el correo de nuevo. Revisa también el spam.")}

      :error ->
        {:noreply,
         put_flash(
           socket,
           :error,
           "Ya te lo mandamos varias veces. Intenta de nuevo en una hora."
         )}
    end
  end

  def handle_event("add_roll", _p, socket) do
    keys = socket.assigns.roll_keys

    if length(keys) >= 10 do
      {:noreply, put_flash(socket, :error, "Máximo 10 rollos por solicitud.")}
    else
      key = Enum.max(keys, fn -> -1 end) + 1

      {:noreply,
       socket
       |> assign(:roll_keys, keys ++ [key])
       |> update(:params, &put_in(&1, ["rolls", to_string(key)], %{"format" => "35mm"}))}
    end
  end

  def handle_event("remove_roll", %{"key" => key}, socket) do
    keys = Enum.reject(socket.assigns.roll_keys, &(to_string(&1) == key))

    if keys == [] do
      {:noreply, socket}
    else
      {:noreply,
       socket
       |> assign(:roll_keys, keys)
       |> update(:params, &update_in(&1, ["rolls"], fn rolls -> Map.delete(rolls, key) end))}
    end
  end

  def handle_event("validate", %{"request" => params}, socket) do
    {:noreply, assign(socket, :params, merge_params(socket, params))}
  end

  def handle_event("submit", %{"request" => params}, socket) do
    params = merge_params(socket, params)

    attrs =
      params
      |> Map.take(~w(pickup_address preferred_window notes))
      |> Map.put("rolls", rolls_list(socket.assigns.roll_keys, params))

    case Requests.create(socket.assigns.user, attrs) do
      {:ok, _request} ->
        {:noreply,
         socket
         |> reset_form()
         |> load()
         |> put_flash(:info, "Listo. Miguel revisará tu solicitud y te avisamos por correo.")}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, socket |> assign(:params, params) |> assign(:errors, errors(changeset))}

      {:error, :too_many_open} ->
        {:noreply,
         put_flash(
           socket,
           :error,
           "Ya tienes 3 solicitudes abiertas. Espera a que se atiendan o cancela alguna."
         )}

      {:error, :unconfirmed} ->
        {:noreply,
         put_flash(socket, :error, "Confirma tu correo para poder pedir una recolección.")}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "No se pudo enviar la solicitud. Intenta de nuevo.")}
    end
  end

  # The bill link is created on demand, and only for a closed bill that is the customer's own.
  def handle_event(
        "open_ticket",
        %{"id" => id},
        %{assigns: %{customer: %{id: customer_id}}} = socket
      ) do
    with {order_id, ""} <- Integer.parse(id),
         %{} = order <- Orders.get_closed_for_customer(order_id, customer_id),
         {:ok, %{bill_token: token}} <- Orders.generate_bill_token(order) do
      {:noreply, redirect(socket, to: "/cuenta/" <> token)}
    else
      _ -> {:noreply, put_flash(socket, :error, "No encontramos ese ticket.")}
    end
  end

  def handle_event("open_ticket", _params, socket), do: {:noreply, socket}

  def handle_event("cancel_request", %{"id" => id}, socket) do
    case Requests.cancel(socket.assigns.user, String.to_integer(id)) do
      :ok ->
        {:noreply, socket |> load() |> put_flash(:info, "Solicitud cancelada.")}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "Esa solicitud ya no se puede cancelar.")}
    end
  end

  # Browsers omit unchecked checkboxes and unselected radios: keep what we already know.
  defp merge_params(socket, params) do
    old = socket.assigns.params
    rolls = Map.get(params, "rolls", %{})

    merged_rolls =
      Map.new(socket.assigns.roll_keys, fn key ->
        k = to_string(key)
        {k, Map.merge(%{"format" => "35mm"}, Map.get(rolls, k, %{}))}
      end)

    old |> Map.merge(Map.delete(params, "rolls")) |> Map.put("rolls", merged_rolls)
  end

  defp rolls_list(keys, params) do
    Enum.map(keys, fn key -> params["rolls"][to_string(key)] || %{} end)
  end

  defp errors(%Ecto.Changeset{errors: errors}) do
    Map.new(errors, fn {field, {msg, opts}} -> {field, translate_error({msg, opts})} end)
  end

  defp estimate(socket_assigns) do
    services = Map.new(socket_assigns.services ++ socket_assigns.extras, &{&1.id, &1})

    socket_assigns.roll_keys
    |> Enum.map(fn key -> socket_assigns.params["rolls"][to_string(key)] || %{} end)
    |> Enum.reduce(Decimal.new(0), fn roll, acc ->
      case Lab.price_roll(roll, services) do
        {:ok, total} -> Decimal.add(acc, total)
        _ -> acc
      end
    end)
  end

  defp request_label("solicitada"), do: "Esperando respuesta"
  defp request_label("aceptada"), do: "Aceptada"
  defp request_label("recogiendo"), do: "Aceptada"
  defp request_label("completada"), do: "Recogida"
  defp request_label("rechazada"), do: "No se pudo atender"
  defp request_label("cancelada"), do: "Cancelada"

  defp request_badge("solicitada"), do: "badge-warning"
  defp request_badge(s) when s in ~w(aceptada recogiendo completada), do: "badge-success"
  defp request_badge(_), do: "badge-ghost"

  defp format_label("35mm"), do: "35 mm"
  defp format_label("120"), do: "120"
  defp format_label(_), do: "Otro"

  defp order_type_label("takeout"), do: "Para llevar"
  defp order_type_label("dine_in"), do: "En mesa"
  defp order_type_label(_), do: "En el café"

  defp payment_label("efectivo"), do: "Efectivo"
  defp payment_label("tarjeta"), do: "Tarjeta"
  defp payment_label("transferencia"), do: "Transferencia"
  defp payment_label(_), do: nil

  defp ticket_date(nil), do: ""

  defp ticket_date(%DateTime{} = dt) do
    local = DateTime.add(dt, -6 * 3600)

    "#{local.day} #{Enum.at(~w(ene feb mar abr may jun jul ago sep oct nov dic), local.month - 1)} #{local.year}"
  end

  defp tracking_path(order), do: "/rollo/" <> order.tracking_token

  defp scheduled_text(%Date{day: d, month: m}),
    do:
      "#{d} de #{Enum.at(~w(enero febrero marzo abril mayo junio julio agosto septiembre octubre noviembre diciembre), m - 1)}"

  @impl true
  def render(assigns) do
    assigns = assign(assigns, :estimate, estimate(assigns))

    ~H"""
    <SiteComponents.site_navbar
      nav_open={@nav_open}
      current_page={:cuenta}
      current_user={@current_user}
    />
    <.flash_group flash={@flash} />

    <div class="min-h-screen bg-base-200 pt-20 pb-12">
      <div class="max-w-lg mx-auto px-4 space-y-5">
        <div>
          <h1 class="text-2xl font-bold text-base-content">Hola, {first_name(@user.name)}</h1>
          <p class="text-sm text-base-content/70">Tu cuenta de La Vera Film House en CRC.</p>
        </div>

        <section
          :if={is_nil(@user.confirmed_at)}
          class="rounded-2xl border border-warning/50 bg-warning/10 p-4 space-y-3"
        >
          <h2 class="font-semibold">Confirma tu correo</h2>
          <p class="text-sm">
            Te mandamos un enlace a <strong class="break-all">{@user.email}</strong>. Ábrelo para poder pedir que pasemos por tus rollos.
          </p>
          <button
            id="resend-confirmation"
            phx-click="resend_confirmation"
            phx-disable-with="Enviando…"
            class="btn btn-outline h-12 min-h-12 w-full"
          >
            Reenviar correo
          </button>
        </section>

        <section
          :if={@loyalty}
          id="loyalty"
          class="rounded-2xl bg-base-100 border border-base-300 p-4 sm:p-5 space-y-3"
        >
          <h2 class="font-semibold text-lg">Tus sellos</h2>
          <p class="text-sm text-base-content/70">
            <span class="font-semibold text-base-content tabular-nums">{@loyalty.visit_count}</span>
            {if @loyalty.visit_count == 1, do: "visita registrada", else: "visitas registradas"} en el café.
          </p>

          <div :if={@loyalty.next} class="space-y-2">
            <div
              :if={@loyalty.next.required <= 12}
              class="flex flex-wrap gap-2"
              role="img"
              aria-label={"#{@loyalty.next.filled} de #{@loyalty.next.required} sellos"}
            >
              <span
                :for={i <- 1..@loyalty.next.required}
                class={[
                  "size-9 rounded-full grid place-items-center border-2",
                  if(i <= @loyalty.next.filled,
                    do: "bg-primary border-primary text-primary-content",
                    else: "border-base-300 text-base-content/30"
                  )
                ]}
              >
                <.icon
                  name={if i <= @loyalty.next.filled, do: "hero-check", else: "hero-gift"}
                  class="size-4"
                />
              </span>
            </div>
            <progress
              :if={@loyalty.next.required > 12}
              class="progress progress-primary w-full"
              value={@loyalty.next.filled}
              max={@loyalty.next.required}
            ></progress>
            <p class="text-sm">
              {if @loyalty.next.remaining == 1,
                do: "Te falta 1 visita",
                else: "Te faltan #{@loyalty.next.remaining} visitas"} para:
              <strong>{@loyalty.next.benefit || @loyalty.next.name}</strong>
            </p>
          </div>

          <ul :if={@loyalty.rewards != []} class="divide-y divide-base-300 text-sm">
            <li :for={r <- @loyalty.rewards} class="py-2 flex items-center justify-between gap-3">
              <span class="min-w-0 break-words">{r.benefit_snapshot || r.loyalty_reward.name}</span>
              <span class={[
                "badge shrink-0",
                if(r.status == "earned", do: "badge-success", else: "badge-ghost")
              ]}>
                {if r.status == "earned", do: "Disponible", else: "Canjeada"}
              </span>
            </li>
          </ul>
          <p
            :if={@loyalty.visit_count == 0 and @loyalty.rewards == []}
            class="text-sm text-base-content/70"
          >
            Cuando pidas en el café, avisa que quieres que te registremos para empezar a juntar sellos.
          </p>
        </section>

        <section
          :if={@tickets != []}
          id="tickets"
          class="rounded-2xl bg-base-100 border border-base-300 p-4 sm:p-5 space-y-3"
        >
          <h2 class="font-semibold text-lg">Tus cuentas del café</h2>
          <ul class="divide-y divide-base-300">
            <li
              :for={t <- @tickets}
              id={"ticket-#{t.id}"}
              class="py-3 flex items-center justify-between gap-3"
            >
              <div class="min-w-0">
                <p class="font-medium">{ticket_date(t.closed_at)}</p>
                <p class="text-sm text-base-content/70">
                  {order_type_label(t.order_type)}<span :if={payment_label(t.payment_method)}> · {payment_label(
                    t.payment_method
                  )}</span><span :if={t.discount_percentage && t.discount_percentage > 0}> · {t.discount_percentage}% de descuento</span>
                </p>
              </div>
              <div class="flex items-center gap-2 shrink-0">
                <span class="font-semibold tabular-nums">{money(t.total)}</span>
                <button
                  phx-click="open_ticket"
                  phx-value-id={t.id}
                  class="btn btn-outline btn-sm min-h-11"
                >
                  Ver ticket
                </button>
              </div>
            </li>
          </ul>
        </section>

        <h2
          :if={@user.confirmed_at}
          class="pt-2 flex items-center gap-2 text-xl font-bold text-base-content"
        >
          <.icon name="hero-film" class="size-5 text-primary" /> La Vera Film House
        </h2>

        <section
          :if={@user.confirmed_at}
          class="rounded-2xl bg-base-100 border border-base-300 p-4 sm:p-5 space-y-4"
        >
          <div>
            <h2 class="font-semibold text-lg">Pedir que pasemos por tus rollos</h2>
            <p class="text-sm text-base-content/70">
              Miguel revisa cada solicitud y te confirma el día por correo. Pagas en el café al recoger tus fotos.
            </p>
          </div>

          <form id="request-form" phx-change="validate" phx-submit="submit" class="space-y-4">
            <div :for={key <- @roll_keys} class="rounded-xl bg-base-200 p-3 space-y-3">
              <div class="flex items-center justify-between">
                <p class="font-medium">Rollo {Enum.find_index(@roll_keys, &(&1 == key)) + 1}</p>
                <button
                  :if={length(@roll_keys) > 1}
                  type="button"
                  phx-click="remove_roll"
                  phx-value-key={key}
                  aria-label="Quitar este rollo"
                  class="btn btn-ghost btn-sm min-h-11 min-w-11"
                >
                  <.icon name="hero-trash" class="size-4" />
                </button>
              </div>

              <fieldset>
                <legend class="text-sm font-medium mb-1">Formato</legend>
                <div class="grid grid-cols-3 gap-2">
                  <label
                    :for={f <- ~w(35mm 120 otro)}
                    class="flex items-center justify-center min-h-11 rounded-xl border border-base-300 bg-base-100 text-sm font-medium cursor-pointer has-[:checked]:border-primary has-[:checked]:bg-primary/10 has-[:focus-visible]:ring-2 has-[:focus-visible]:ring-primary"
                  >
                    <input
                      type="radio"
                      name={"request[rolls][#{key}][format]"}
                      value={f}
                      checked={@params["rolls"][to_string(key)]["format"] == f}
                      class="sr-only"
                    />
                    {format_label(f)}
                  </label>
                </div>
              </fieldset>

              <div>
                <label for={"roll_#{key}_service"} class="text-sm font-medium block mb-1">Servicio</label>
                <select
                  id={"roll_#{key}_service"}
                  name={"request[rolls][#{key}][service_id]"}
                  class="select select-bordered w-full h-12"
                >
                  <option value="">Elige un servicio</option>
                  <option
                    :for={s <- @services}
                    value={s.id}
                    selected={
                      to_string(@params["rolls"][to_string(key)]["service_id"]) == to_string(s.id)
                    }
                  >
                    {s.name} — {money(s.price)}
                  </option>
                </select>
              </div>

              <fieldset :if={@extras != []}>
                <legend class="text-sm font-medium mb-1">Extras (opcional)</legend>
                <label
                  :for={e <- @extras}
                  class="flex items-center gap-3 min-h-11 text-sm cursor-pointer"
                >
                  <input
                    type="checkbox"
                    name={"request[rolls][#{key}][extra_ids][]"}
                    value={e.id}
                    checked={
                      to_string(e.id) in List.wrap(@params["rolls"][to_string(key)]["extra_ids"])
                    }
                    class="checkbox checkbox-primary"
                  />
                  <span>{e.name} (+{money(e.price)})</span>
                </label>
              </fieldset>

              <div>
                <label for={"roll_#{key}_label"} class="text-sm font-medium block mb-1">
                  Película (opcional)
                </label>
                <input
                  id={"roll_#{key}_label"}
                  type="text"
                  name={"request[rolls][#{key}][film_label]"}
                  value={@params["rolls"][to_string(key)]["film_label"]}
                  maxlength="60"
                  placeholder="Ej. Kodak Gold 200"
                  class="input input-bordered w-full h-12"
                />
              </div>
            </div>

            <p :if={@errors[:rolls]} role="alert" class="text-sm text-error">{@errors[:rolls]}</p>

            <button type="button" phx-click="add_roll" class="btn btn-outline h-12 min-h-12 w-full">
              <.icon name="hero-plus" class="size-5" /> Agregar otro rollo
            </button>

            <div>
              <label for="request_address" class="text-sm font-medium block mb-1">Dirección donde pasamos</label>
              <textarea
                id="request_address"
                name="request[pickup_address]"
                rows="2"
                maxlength="300"
                placeholder="Calle, número, colonia y referencias"
                class={[
                  "textarea textarea-bordered w-full",
                  @errors[:pickup_address] && "textarea-error"
                ]}
              >{@params["pickup_address"]}</textarea>
              <p :if={@errors[:pickup_address]} role="alert" class="text-sm text-error mt-1">
                {@errors[:pickup_address]}
              </p>
            </div>

            <div>
              <label for="request_window" class="text-sm font-medium block mb-1">
                ¿Cuándo te viene bien? (opcional)
              </label>
              <input
                id="request_window"
                type="text"
                name="request[preferred_window]"
                value={@params["preferred_window"]}
                maxlength="100"
                placeholder="Ej. entre semana por la tarde"
                class="input input-bordered w-full h-12"
              />
            </div>

            <div>
              <label for="request_notes" class="text-sm font-medium block mb-1">Notas (opcional)</label>
              <textarea
                id="request_notes"
                name="request[notes]"
                rows="2"
                maxlength="500"
                class="textarea textarea-bordered w-full"
              >{@params["notes"]}</textarea>
            </div>

            <div class="flex items-center justify-between rounded-xl bg-base-200 px-4 py-3">
              <span class="text-sm">Total estimado</span>
              <span class="text-xl font-bold tabular-nums">{money(@estimate)}</span>
            </div>

            <button
              type="submit"
              phx-disable-with="Enviando…"
              class="btn btn-primary h-12 min-h-12 w-full"
            >
              Enviar solicitud
            </button>
          </form>
        </section>

        <section
          :if={@requests != []}
          class="rounded-2xl bg-base-100 border border-base-300 p-4 sm:p-5 space-y-3"
        >
          <h2 class="font-semibold text-lg">Tus solicitudes</h2>
          <ul class="divide-y divide-base-300">
            <li :for={r <- @requests} id={"request-#{r.id}"} class="py-3 space-y-1">
              <div class="flex items-center justify-between gap-2">
                <p class="font-medium">{roll_count(r.rolls)}</p>
                <span class={["badge", request_badge(r.status)]}>{request_label(r.status)}</span>
              </div>
              <p class="text-sm text-base-content/70 break-words">{r.pickup_address}</p>
              <p
                :if={r.scheduled_on && r.status in ~w(aceptada recogiendo)}
                class="text-sm font-medium"
              >
                Pasamos el {scheduled_text(r.scheduled_on)}
              </p>
              <p :if={r.response_note} class="text-sm rounded-lg bg-base-200 p-2 whitespace-pre-line">
                {r.response_note}
              </p>
              <button
                :if={r.status in ~w(solicitada aceptada)}
                phx-click="cancel_request"
                phx-value-id={r.id}
                data-confirm="¿Cancelar esta solicitud?"
                class="btn btn-ghost btn-sm min-h-11 text-error px-0"
              >
                Cancelar solicitud
              </button>
            </li>
          </ul>
        </section>

        <section
          :if={@orders != []}
          class="rounded-2xl bg-base-100 border border-base-300 p-4 sm:p-5 space-y-3"
        >
          <h2 class="font-semibold text-lg">Tus bolsas</h2>
          <ul class="divide-y divide-base-300">
            <li :for={o <- @orders} class="py-3 flex items-center justify-between gap-3">
              <div class="min-w-0">
                <p class="font-mono font-semibold tracking-wider">{o.code}</p>
                <p class="text-sm text-base-content/70">
                  {roll_count(o.rolls)} · {local_time(o.inserted_at)}
                </p>
              </div>
              <div class="flex items-center gap-2 shrink-0">
                <.status_badge status={o.status} />
                <a href={tracking_path(o)} class="btn btn-outline btn-sm min-h-11">Ver</a>
              </div>
            </li>
          </ul>
        </section>
      </div>
    </div>
    """
  end
end
