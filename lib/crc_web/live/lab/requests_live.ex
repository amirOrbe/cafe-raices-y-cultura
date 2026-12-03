defmodule CRCWeb.Lab.RequestsLive do
  @moduledoc "Pickup requests from customer accounts: accept with a date, reject with a reason, register the pickup."
  use CRCWeb, :live_view

  import CRCWeb.LabComponents

  alias CRC.Lab
  alias CRC.Lab.Requests

  @months ~w(enero febrero marzo abril mayo junio julio agosto septiembre octubre noviembre diciembre)

  @impl true
  def mount(_params, _session, socket) do
    if Lab.lab_manager?(socket.assigns.current_user) do
      if connected?(socket), do: Requests.subscribe()

      {:ok, socket |> assign(:page_title, "Solicitudes de recolección") |> load()}
    else
      {:ok,
       socket
       |> put_flash(:error, "No tienes permiso para acceder a esta sección.")
       |> push_navigate(to: "/laboratorio")}
    end
  end

  defp load(socket) do
    socket
    |> assign(:requests, Requests.list_for_lab())
    |> assign(:services, Lab.services_by_id())
    |> assign(:default_date, tomorrow())
  end

  @impl true
  def handle_info({:lab_request_updated, _}, socket), do: {:noreply, load(socket)}

  @impl true
  def handle_event("decide", %{"request_id" => id, "decision" => decision} = params, socket) do
    id = String.to_integer(id)
    user = socket.assigns.current_user

    result =
      case decision do
        "accept" -> Requests.accept(user, id, params)
        "reject" -> Requests.reject(user, id, params)
      end

    case result do
      :ok ->
        {:noreply, socket |> load() |> put_flash(:info, decided_message(decision))}

      {:error, :invalid_date} ->
        {:noreply, put_flash(socket, :error, "Elige el día en que pasarás por los rollos.")}

      {:error, :date_in_past} ->
        {:noreply, put_flash(socket, :error, "Esa fecha ya pasó. Elige hoy o un día futuro.")}

      {:error, _} ->
        {:noreply, socket |> load() |> put_flash(:error, "Esa solicitud ya fue atendida.")}
    end
  end

  def handle_event("register_pickup", %{"id" => id}, socket) do
    case Requests.register_pickup(socket.assigns.current_user, String.to_integer(id)) do
      {:ok, order} ->
        {:noreply,
         socket
         |> put_flash(:info, "Bolsa #{order.code} creada. Escribe el código en la bolsa.")
         |> push_navigate(to: "/laboratorio/#{order.id}")}

      {:error, _} ->
        {:noreply,
         socket
         |> load()
         |> put_flash(:error, "No se pudo registrar la recolección. Revisa la solicitud.")}
    end
  end

  defp decided_message("accept"), do: "Solicitud aceptada. Le avisamos al cliente por correo."
  defp decided_message("reject"), do: "Solicitud rechazada. Le avisamos al cliente por correo."

  defp tomorrow do
    DateTime.utc_now()
    |> DateTime.add(86_400 - 6 * 3600)
    |> DateTime.to_date()
    |> Date.to_iso8601()
  end

  defp today do
    DateTime.utc_now() |> DateTime.add(-6 * 3600) |> DateTime.to_date() |> Date.to_iso8601()
  end

  defp status_label("solicitada"), do: "Por revisar"
  defp status_label(s) when s in ~w(aceptada recogiendo), do: "Agendada"
  defp status_label("completada"), do: "Recogida"
  defp status_label("rechazada"), do: "Rechazada"
  defp status_label("cancelada"), do: "Cancelada por el cliente"

  defp badge("solicitada"), do: "badge-warning"
  defp badge(s) when s in ~w(aceptada recogiendo completada), do: "badge-success"
  defp badge(_), do: "badge-ghost"

  defp date_text(%Date{day: d, month: m}), do: "#{d} de #{Enum.at(@months, m - 1)}"

  defp roll_line(roll, services) do
    service = services[roll["service_id"]]
    extras = roll["extra_ids"] |> List.wrap() |> Enum.map(&services[&1]) |> Enum.reject(&is_nil/1)

    [
      roll["format"],
      roll["film_label"],
      service && service.name,
      extras != [] && "+ " <> Enum.map_join(extras, ", ", & &1.name)
    ]
    |> Enum.filter(& &1)
    |> Enum.join(" · ")
  end

  defp estimate(request, services) do
    Enum.reduce(request.rolls, Decimal.new(0), fn roll, acc ->
      case Lab.price_roll(roll, services) do
        {:ok, total} -> Decimal.add(acc, total)
        _ -> acc
      end
    end)
  end

  @impl true
  def render(assigns) do
    assigns = assign(assigns, :today, today())

    ~H"""
    <div class="max-w-2xl mx-auto space-y-4">
      <h1 class="text-xl font-bold text-base-content">Solicitudes de recolección</h1>

      <p
        :if={@requests == []}
        class="rounded-xl bg-base-100 border border-base-300 p-6 text-center text-base-content/70"
      >
        Todavía no hay solicitudes. Cuando un cliente pida que pases por sus rollos, aparecerá aquí.
      </p>

      <.panel :for={r <- @requests} id={"request-#{r.id}"} class="p-4 sm:p-5 space-y-3">
        <div class="flex items-start justify-between gap-3">
          <div class="min-w-0">
            <p class="font-semibold">{r.customer.name}</p>
            <a href={"tel:#{r.customer.phone}"} class="flex items-center gap-2 min-h-11 text-primary">
              <.icon name="hero-phone" class="size-4" /> {r.customer.phone}
            </a>
          </div>
          <span class={["badge shrink-0", badge(r.status)]}>{status_label(r.status)}</span>
        </div>

        <p class="flex items-start gap-2 text-sm">
          <.icon name="hero-home" class="size-4 shrink-0 mt-0.5" />
          <span class="break-words">{r.pickup_address}</span>
        </p>
        <p :if={r.preferred_window} class="text-sm text-base-content/80">
          Le viene bien: {r.preferred_window}
        </p>
        <p :if={r.notes} class="text-sm rounded-lg bg-base-200 p-3 whitespace-pre-line">{r.notes}</p>

        <ul class="text-sm divide-y divide-base-300">
          <li :for={{roll, i} <- Enum.with_index(r.rolls, 1)} class="py-1.5">
            {i}. {roll_line(roll, @services)}
          </li>
        </ul>
        <p class="text-sm">
          Estimado: <span class="font-semibold tabular-nums">{money(estimate(r, @services))}</span>
          <span class="text-base-content/70">(se calcula con los precios del día de la recolección)</span>
        </p>

        <p :if={r.scheduled_on && r.status in ~w(aceptada recogiendo)} class="font-medium">
          Pasas el {date_text(r.scheduled_on)}
        </p>

        <form
          :if={r.status == "solicitada"}
          id={"decide-#{r.id}"}
          phx-submit="decide"
          class="rounded-xl bg-base-200 p-3 space-y-3"
        >
          <input type="hidden" name="request_id" value={r.id} />
          <div>
            <label for={"date-#{r.id}"} class="text-sm font-medium block mb-1">¿Qué día pasas?</label>
            <input
              id={"date-#{r.id}"}
              type="date"
              name="scheduled_on"
              value={@default_date}
              min={@today}
              class="input input-bordered w-full h-12"
            />
          </div>
          <div>
            <label for={"note-#{r.id}"} class="text-sm font-medium block mb-1">
              Mensaje para el cliente (opcional)
            </label>
            <textarea
              id={"note-#{r.id}"}
              name="response_note"
              rows="2"
              maxlength="500"
              class="textarea textarea-bordered w-full"
            ></textarea>
          </div>
          <div class="grid grid-cols-2 gap-2">
            <button type="submit" name="decision" value="accept" class="btn btn-primary h-12 min-h-12">
              Aceptar
            </button>
            <button type="submit" name="decision" value="reject" class="btn btn-outline h-12 min-h-12">
              Rechazar
            </button>
          </div>
        </form>

        <button
          :if={r.status == "aceptada"}
          phx-click="register_pickup"
          phx-value-id={r.id}
          phx-disable-with="Creando bolsa…"
          data-confirm="¿Ya tienes los rollos contigo? Se creará la bolsa con su código."
          class="btn btn-primary h-12 min-h-12 w-full"
        >
          Ya recogí los rollos
        </button>

        <.link
          :if={r.status == "completada" && r.lab_order_id}
          navigate={"/laboratorio/#{r.lab_order_id}"}
          class="btn btn-outline h-11 min-h-11 w-full"
        >
          Ver la bolsa
        </.link>
      </.panel>
    </div>
    """
  end
end
