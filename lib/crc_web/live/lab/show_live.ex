defmodule CRCWeb.Lab.ShowLive do
  @moduledoc "One bag: customer, rolls, chain of custody, next actions, payment on delivery and printable label."
  use CRCWeb, :live_view

  import CRCWeb.LabComponents

  alias CRC.Lab

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    case load_order(id) do
      nil ->
        {:ok,
         socket
         |> put_flash(:error, "No encontramos ese pedido.")
         |> push_navigate(to: "/laboratorio")}

      order ->
        if connected?(socket), do: Lab.subscribe()

        {:ok,
         socket
         |> assign(:page_title, order.code)
         |> assign(:order, order)
         |> assign(:confirm_cancel, false)
         |> assign(:payment_error, nil)}
    end
  end

  defp load_order(id) do
    case Integer.parse(to_string(id)) do
      {int, ""} -> Lab.get_order!(int)
      _ -> nil
    end
  rescue
    Ecto.NoResultsError -> nil
  end

  @impl true
  def handle_info({:lab_order_updated, id}, socket) do
    if id == socket.assigns.order.id,
      do: {:noreply, assign(socket, :order, Lab.get_order!(id))},
      else: {:noreply, socket}
  end

  @impl true
  def handle_event("advance", %{"to" => to}, socket) do
    run(socket, to, [])
  end

  # No radio chosen means the key is absent from the params: let the changeset report it.
  def handle_event("deliver", params, socket) do
    run(socket, "entregado", payment: %{"payment_method" => params["payment_method"]})
  end

  def handle_event("ask_cancel", _params, socket),
    do: {:noreply, assign(socket, :confirm_cancel, true)}

  def handle_event("keep", _params, socket),
    do: {:noreply, assign(socket, :confirm_cancel, false)}

  def handle_event("cancel_order", _params, socket) do
    socket |> assign(:confirm_cancel, false) |> run("cancelado", [])
  end

  defp run(socket, to, opts) do
    %{order: order, current_user: user} = socket.assigns

    case Lab.transition(order, to, user, opts) do
      {:ok, updated} ->
        {:noreply,
         socket
         |> assign(:order, updated)
         |> assign(:payment_error, nil)
         |> put_flash(:info, "#{updated.code}: #{Lab.status_label(updated.status)}.")}

      {:error, %Ecto.Changeset{}} ->
        {:noreply, assign(socket, :payment_error, "Elige cómo pagó el cliente.")}

      {:error, _} ->
        {:noreply,
         socket
         |> assign(:order, Lab.get_order!(order.id))
         |> put_flash(:error, "Ese paso ya no está disponible. Revisa el estado actual.")}
    end
  end

  defp tracking_url(order), do: CRCWeb.Endpoint.url() <> "/rollo/" <> order.tracking_token

  defp extras_text(%{extras: extras}) do
    Enum.map_join(extras, ", ", & &1["name"])
  end

  defp method_label("efectivo"), do: "Efectivo"
  defp method_label("tarjeta"), do: "Tarjeta"
  defp method_label("transferencia"), do: "Transferencia"
  defp method_label(other), do: other

  @impl true
  def render(assigns) do
    assigns =
      assign(assigns, :next, Lab.available_transitions(assigns.order, assigns.current_user))

    ~H"""
    <div class="max-w-2xl mx-auto space-y-4">
      <.link
        navigate="/laboratorio"
        class="inline-flex items-center gap-1 text-sm text-base-content/70 hover:text-base-content print:hidden min-h-11"
      >
        <.icon name="hero-arrow-left" class="size-4" /> Tablero
      </.link>

      <%!-- Printable bag label — the only thing visible when printing --%>
      <div class="hidden print:block border-4 border-black rounded-xl p-6 text-black bg-white text-center">
        <p class="text-sm tracking-wide">La Vera Film House · CRC</p>
        <p class="font-mono text-7xl font-black tracking-widest my-4">{@order.code}</p>
        <p class="text-2xl font-semibold">{@order.customer.name}</p>
        <p class="text-lg mt-1">{roll_count(@order.rolls)} · {local_time(@order.inserted_at)}</p>
      </div>

      <div class="space-y-4 print:hidden">
        <.panel class="p-4 sm:p-5 space-y-3">
          <div class="flex items-start justify-between gap-3">
            <div>
              <p class="font-mono text-3xl font-bold tracking-widest tabular-nums">{@order.code}</p>
              <p class="text-sm text-base-content/70 mt-1">
                Recibido {local_time(@order.inserted_at)}
              </p>
            </div>
            <.status_badge status={@order.status} class="mt-1" />
          </div>

          <div :if={@next != []} class="flex flex-col sm:flex-row gap-2 pt-1">
            <button
              :for={to <- @next}
              :if={to not in ~w(entregado cancelado)}
              phx-click="advance"
              phx-value-to={to}
              phx-disable-with="Guardando…"
              class="btn btn-primary h-12 min-h-12 flex-1"
            >
              {Lab.action_label(to)}
            </button>
          </div>

          <form
            :if={"entregado" in @next}
            phx-submit="deliver"
            class="rounded-xl bg-base-200 p-3 space-y-3"
          >
            <p class="font-medium">
              Cobra <span class="tabular-nums font-bold">{money(@order.total)}</span>
              y entrega la bolsa
            </p>
            <fieldset>
              <legend class="sr-only">Cómo pagó</legend>
              <div class="grid grid-cols-3 gap-2">
                <label
                  :for={m <- ~w(efectivo tarjeta transferencia)}
                  class="flex items-center justify-center min-h-12 rounded-xl border border-base-300 bg-base-100 text-sm font-medium cursor-pointer has-[:checked]:border-primary has-[:checked]:bg-primary/10 has-[:focus-visible]:ring-2 has-[:focus-visible]:ring-primary"
                >
                  <input type="radio" name="payment_method" value={m} class="sr-only" />
                  {method_label(m)}
                </label>
              </div>
              <p :if={@payment_error} role="alert" class="text-sm text-error mt-2">
                {@payment_error}
              </p>
            </fieldset>
            <button
              type="submit"
              phx-disable-with="Guardando…"
              class="btn btn-success h-12 min-h-12 w-full"
            >
              Entregar y marcar pagado
            </button>
          </form>
        </.panel>

        <.panel class="p-4 sm:p-5 space-y-2">
          <h2 class="font-semibold">Cliente</h2>
          <p class="font-medium">{@order.customer.name}</p>
          <a
            href={"tel:#{@order.customer.phone}"}
            class="flex items-center gap-2 min-h-11 text-primary"
          >
            <.icon name="hero-phone" class="size-4" /> {@order.customer.phone}
          </a>
          <p
            :if={@order.customer.email}
            class="flex items-center gap-2 text-sm text-base-content/70 break-all"
          >
            <.icon name="hero-envelope" class="size-4 shrink-0" /> {@order.customer.email}
          </p>
          <p :if={@order.origin == "domicilio"} class="flex items-start gap-2 text-sm">
            <.icon name="hero-home" class="size-4 shrink-0 mt-0.5" />
            <span>Recolección a domicilio: {@order.pickup_address}</span>
          </p>
          <p :if={@order.notes} class="text-sm rounded-lg bg-base-200 p-3 whitespace-pre-line">
            {@order.notes}
          </p>
        </.panel>

        <.panel class="p-4 sm:p-5">
          <h2 class="font-semibold mb-2">{roll_count(@order.rolls)}</h2>
          <ul class="divide-y divide-base-300">
            <li
              :for={{roll, i} <- Enum.with_index(@order.rolls, 1)}
              class="py-2 flex items-start justify-between gap-3"
            >
              <div class="min-w-0">
                <p class="font-medium">
                  {i}. {roll.format}<span :if={roll.film_label}> · {roll.film_label}</span>
                </p>
                <p class="text-sm text-base-content/70">{roll.service_name}</p>
                <p :if={roll.extras != []} class="text-sm text-base-content/70">
                  + {extras_text(roll)}
                </p>
              </div>
              <span class="tabular-nums font-medium">{money(roll.line_total)}</span>
            </li>
          </ul>
          <div class="flex items-center justify-between pt-3 border-t border-base-300 mt-1">
            <div>
              <p class="font-semibold">Total</p>
              <p class="text-sm text-base-content/70">
                <%= if @order.payment_status == "pagado" do %>
                  Pagado en {method_label(@order.payment_method)} · {local_time(@order.paid_at)}
                <% else %>
                  Pendiente de cobro
                <% end %>
              </p>
            </div>
            <span class="text-2xl font-bold tabular-nums">{money(@order.total)}</span>
          </div>
        </.panel>

        <.panel class="p-4 sm:p-5">
          <h2 class="font-semibold mb-3">Recorrido de la bolsa</h2>
          <ol class="space-y-3">
            <li :for={e <- Enum.reverse(@order.events)} class="flex gap-3">
              <span class="mt-1.5 size-2.5 rounded-full bg-primary shrink-0"></span>
              <div class="min-w-0">
                <p class="font-medium">{Lab.status_label(e.to_status)}</p>
                <p class="text-sm text-base-content/70">
                  {local_time(e.inserted_at)}<span :if={e.user}> · {first_name(e.user.name)}</span>
                </p>
                <p :if={e.emailed_at} class="text-sm text-success flex items-center gap-1">
                  <.icon name="hero-envelope" class="size-4" /> Avisamos al cliente por correo
                </p>
                <p :if={e.note} class="text-sm">{e.note}</p>
              </div>
            </li>
          </ol>
        </.panel>

        <.panel
          :if={Lab.lab_manager?(@current_user) and @order.status != "cancelado"}
          class="p-4 sm:p-5"
        >
          <.live_component
            module={CRCWeb.Lab.GalleryComponent}
            id="gallery"
            order={@order}
            current_user={@current_user}
          />
        </.panel>

        <.panel class="p-4 sm:p-5 space-y-3">
          <h2 class="font-semibold">Para el cliente</h2>
          <div class="flex flex-col sm:flex-row gap-2">
            <button
              type="button"
              onclick="window.print()"
              class="btn btn-outline h-11 min-h-11 flex-1"
            >
              <.icon name="hero-printer" class="size-5" /> Imprimir etiqueta de la bolsa
            </button>
            <button
              type="button"
              id="copy-tracking"
              data-url={tracking_url(@order)}
              onclick="navigator.clipboard.writeText(this.dataset.url).then(() => { this.querySelector('span').textContent = '¡Copiado!'; setTimeout(() => this.querySelector('span').textContent = 'Copiar enlace de seguimiento', 1800) })"
              class="btn btn-outline h-11 min-h-11 flex-1"
            >
              <.icon name="hero-link" class="size-5" />
              <span>Copiar enlace de seguimiento</span>
            </button>
          </div>
        </.panel>

        <div :if={"cancelado" in @next} class="text-center pb-6">
          <button
            :if={!@confirm_cancel}
            phx-click="ask_cancel"
            class="btn btn-ghost text-error h-11 min-h-11"
          >
            Cancelar este pedido
          </button>
          <div
            :if={@confirm_cancel}
            class="rounded-xl border border-error/40 bg-error/10 p-3 space-y-2"
          >
            <p class="text-sm">¿Seguro? La bolsa quedará cancelada y no se cobra.</p>
            <div class="flex gap-2 justify-center">
              <button phx-click="keep" class="btn btn-ghost h-11 min-h-11">No, conservar</button>
              <button phx-click="cancel_order" class="btn btn-error h-11 min-h-11">Sí, cancelar</button>
            </div>
          </div>
        </div>
      </div>
    </div>
    """
  end
end
