defmodule CRCWeb.Lab.BoardLive do
  @moduledoc "Board of every bag in the lab flow, grouped by who has to act next."
  use CRCWeb, :live_view

  import CRCWeb.LabComponents

  alias CRC.Lab

  # tab id => {label, statuses}
  @tabs [
    {"activos", "Activos", ~w(recibido recogido en_proceso listo devuelto)},
    {"por_recoger", "Por recoger", ~w(recibido)},
    {"en_vera", "En La Vera", ~w(recogido en_proceso listo)},
    {"en_crc", "Esperan en CRC", ~w(devuelto)},
    {"cerrados", "Cerrados", ~w(entregado cancelado)}
  ]

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Lab.subscribe()
      CRC.Lab.Requests.subscribe()
    end

    {:ok,
     socket
     |> assign(:page_title, "La Vera Film House")
     |> assign(:tabs, @tabs)
     |> assign(:tab, "activos")
     |> assign(:query, "")
     |> load()}
  end

  defp load(socket) do
    {_, _, statuses} = List.keyfind(@tabs, socket.assigns.tab, 0)
    orders = Lab.list_orders(statuses: statuses, query: socket.assigns.query)

    socket
    |> assign(:pending_requests, pending_requests(socket.assigns.current_user))
    |> assign(:orders, orders)
    |> assign(:counts, tab_counts(Lab.status_counts()))
  end

  defp pending_requests(user),
    do: if(Lab.lab_manager?(user), do: CRC.Lab.Requests.count_pending(), else: 0)

  defp tab_counts(by_status) do
    Map.new(@tabs, fn {id, _label, statuses} ->
      {id, statuses |> Enum.map(&Map.get(by_status, &1, 0)) |> Enum.sum()}
    end)
  end

  @impl true
  def handle_event("tab", %{"tab" => tab}, socket) do
    {:noreply, socket |> assign(:tab, tab) |> load()}
  end

  def handle_event("search", %{"query" => query}, socket) do
    {:noreply, socket |> assign(:query, query) |> load()}
  end

  def handle_event("advance", %{"id" => id, "to" => to}, socket) do
    user = socket.assigns.current_user

    socket =
      with %{} = order <- Lab.get_order!(id),
           {:ok, updated} <- Lab.transition(order, to, user) do
        put_flash(socket, :info, "#{updated.code}: #{Lab.status_label(updated.status)}.")
      else
        _ -> put_flash(socket, :error, "Ese paso ya no está disponible. Revisa el estado actual.")
      end

    {:noreply, load(socket)}
  end

  @impl true
  def handle_info({:lab_order_updated, _id}, socket), do: {:noreply, load(socket)}
  def handle_info({:lab_request_updated, _id}, socket), do: {:noreply, load(socket)}

  # The one-tap forward step shown on a card; delivery needs the payment form,
  # so it links to the detail screen instead.
  defp quick_action(order, user) do
    order
    |> Lab.available_transitions(user)
    |> Enum.reject(&(&1 == "cancelado"))
    |> List.first()
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="max-w-6xl mx-auto space-y-4">
      <div class="flex flex-col sm:flex-row sm:items-center gap-3">
        <h1 class="text-xl font-bold text-base-content flex-1">Rollos en el laboratorio</h1>
        <.link
          navigate="/laboratorio/nuevo"
          class="btn btn-primary h-11 min-h-11 w-full sm:w-auto"
        >
          <.icon name="hero-plus" class="size-5" /> Recibir rollos
        </.link>
      </div>

      <.link
        :if={@pending_requests > 0}
        navigate="/laboratorio/solicitudes"
        class="flex items-center justify-between gap-3 rounded-xl border border-warning/50 bg-warning/10 px-4 min-h-12 font-medium"
      >
        <span class="flex items-center gap-2">
          <.icon name="hero-inbox-arrow-down" class="size-5" />
          {if @pending_requests == 1,
            do: "1 solicitud de recolección por revisar",
            else: "#{@pending_requests} solicitudes de recolección por revisar"}
        </span>
        <.icon name="hero-chevron-right" class="size-4" />
      </.link>

      <div class="flex flex-col lg:flex-row lg:items-center gap-3">
        <div class="flex gap-2 overflow-x-auto pb-1 -mx-4 px-4 sm:mx-0 sm:px-0 flex-1" role="tablist">
          <button
            :for={{id, label, _} <- @tabs}
            role="tab"
            aria-selected={to_string(@tab == id)}
            phx-click="tab"
            phx-value-tab={id}
            class={[
              "shrink-0 inline-flex items-center gap-2 h-11 px-4 rounded-full text-sm font-medium border transition-colors",
              if(@tab == id,
                do: "bg-primary text-primary-content border-primary",
                else: "bg-base-100 text-base-content border-base-300 hover:border-primary/40"
              )
            ]}
          >
            {label}
            <span class={[
              "text-xs tabular-nums rounded-full px-1.5 min-w-5 text-center",
              if(@tab == id, do: "bg-primary-content/20", else: "bg-base-200")
            ]}>
              {@counts[id]}
            </span>
          </button>
        </div>

        <form id="lab-search" phx-change="search" phx-submit="search" class="lg:w-72">
          <label class="input input-bordered flex items-center gap-2 h-11 w-full">
            <.icon name="hero-magnifying-glass" class="size-4 text-base-content/50" />
            <input
              type="search"
              name="query"
              value={@query}
              placeholder="Código, nombre o teléfono"
              phx-debounce="250"
              autocomplete="off"
              class="grow"
              aria-label="Buscar por código, nombre o teléfono"
            />
          </label>
        </form>
      </div>

      <div :if={@orders == []} class="text-center py-16 text-base-content/60">
        <.icon name="hero-film" class="size-10 mx-auto mb-3 text-base-content/30" />
        <p :if={@query == ""} class="font-medium">No hay rollos en esta lista.</p>
        <p :if={@query != ""} class="font-medium">Nada coincide con «{@query}».</p>
      </div>

      <ul class="grid gap-3 sm:grid-cols-2 xl:grid-cols-3">
        <li :for={order <- @orders} id={"order-#{order.id}"}>
          <.panel class="p-4 flex flex-col gap-3 h-full">
            <.link navigate={"/laboratorio/#{order.id}"} class="block space-y-2 -m-1 p-1 rounded-lg">
              <div class="flex items-start justify-between gap-2">
                <span class="font-mono text-xl font-bold tracking-wider text-base-content tabular-nums">
                  {order.code}
                </span>
                <.status_badge status={order.status} />
              </div>
              <div>
                <p class="font-medium text-base-content truncate">{order.customer.name}</p>
                <p class="text-sm text-base-content/70 flex flex-wrap items-center gap-x-2">
                  <span>{roll_count(order.rolls)}</span>
                  <span aria-hidden="true">·</span>
                  <span class="tabular-nums">{money(order.total)}</span>
                  <span aria-hidden="true">·</span>
                  <span>{time_ago(order.inserted_at)}</span>
                </p>
                <p
                  :if={order.origin == "domicilio"}
                  class="text-sm text-base-content/70 flex items-center gap-1 mt-0.5"
                >
                  <.icon name="hero-home" class="size-4 shrink-0" /> Recolección a domicilio
                </p>
              </div>
            </.link>

            <% next = quick_action(order, @current_user) %>
            <div :if={next} class="mt-auto">
              <.link
                :if={next == "entregado"}
                navigate={"/laboratorio/#{order.id}"}
                class="btn btn-success h-11 min-h-11 w-full"
              >
                {Lab.action_label(next)}
              </.link>
              <button
                :if={next != "entregado"}
                phx-click="advance"
                phx-value-id={order.id}
                phx-value-to={next}
                phx-disable-with="Guardando…"
                class="btn btn-primary h-11 min-h-11 w-full"
              >
                {Lab.action_label(next)}
              </button>
            </div>
          </.panel>
        </li>
      </ul>
    </div>
    """
  end
end
