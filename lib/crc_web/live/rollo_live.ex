defmodule CRCWeb.RolloLive do
  @moduledoc """
  Public tracking page for a customer's film at La Vera Film House.
  Reached with the long random `tracking_token` (never the short bag code, which
  could be guessed). No login; updates live as the lab moves the bag along.
  """
  use CRCWeb, :live_view

  import CRCWeb.LabComponents

  alias CRC.Lab
  alias CRC.Lab.Galleries

  # Presigned URLs live at most an hour; renew them well before.
  @refresh_ms :timer.minutes(25)

  # {status that reaches this step, label}; "listo" counts as still being in the lab.
  @steps [
    {"recibido", "Recibimos tus rollos en CRC"},
    {"recogido", "Miguel pasó por ellos"},
    {"en_proceso", "Se están revelando"},
    {"devuelto", "Listos para que pases por ellos"},
    {"entregado", "Entregados"}
  ]

  @impl true
  def mount(%{"token" => token}, _session, socket) do
    case fetch(token) do
      nil ->
        {:ok, socket |> put_flash(:error, "No encontramos ese enlace.") |> redirect(to: "/")}

      order ->
        if connected?(socket) do
          Lab.subscribe()
          Process.send_after(self(), :refresh_gallery, @refresh_ms)
        end

        {:ok,
         socket
         |> assign(:page_title, "Tus rollos — La Vera Film House")
         |> assign(:order, order)
         |> assign_gallery()}
    end
  end

  defp fetch(token) do
    Lab.get_order_by_token!(token)
  rescue
    Ecto.NoResultsError -> nil
  end

  # Validity is decided on every load (expires_at vs now), never by the cleanup job.
  defp assign_gallery(socket),
    do: assign(socket, :gallery, Galleries.public_view(socket.assigns.order.id))

  @impl true
  def handle_info({:lab_order_updated, id}, socket) do
    if id == socket.assigns.order.id do
      {:noreply,
       socket
       |> assign(:order, fetch(socket.assigns.order.tracking_token))
       |> assign_gallery()}
    else
      {:noreply, socket}
    end
  end

  def handle_info(:refresh_gallery, socket) do
    Process.send_after(self(), :refresh_gallery, @refresh_ms)
    {:noreply, assign_gallery(socket)}
  end

  defp expires_label(%DateTime{} = dt), do: local_time(dt)

  defp megabytes(bytes), do: "#{Float.round(bytes / 1_048_576, 1)} MB"

  # Index of the step the order has reached; "listo" shares the processing step.
  defp reached("listo"), do: 2
  defp reached(status), do: Enum.find_index(@steps, fn {s, _} -> s == status end) || -1

  defp step_time(order, status) do
    statuses = if status == "en_proceso", do: ~w(en_proceso listo), else: [status]
    event = Enum.find(order.events, &(&1.to_status in statuses))
    event && local_time(event.inserted_at)
  end

  defp headline(%{status: "recibido"}), do: "Tus rollos están en buenas manos"
  defp headline(%{status: "recogido"}), do: "Tus rollos ya van camino al laboratorio"
  defp headline(%{status: s}) when s in ~w(en_proceso listo), do: "Estamos revelando tus rollos"
  defp headline(%{status: "devuelto"}), do: "Tus rollos te esperan en CRC"
  defp headline(%{status: "entregado"}), do: "Ya tienes tus rollos"
  defp headline(%{status: "cancelado"}), do: "Este pedido se canceló"

  defp detail(%{status: "recibido"}),
    do: "Miguel, de La Vera Film House, pasa por ellos. Te avisamos en cuanto salgan."

  defp detail(%{status: "recogido"}), do: "Ya los recogió. En breve empieza el revelado."

  defp detail(%{status: s}) when s in ~w(en_proceso listo),
    do: "Cuando estén listos y de vuelta en el café, aquí verás el aviso."

  defp detail(%{status: "devuelto", total: total}),
    do: "Pasa por ellos cuando quieras. El pago se hace en el café: #{money(total)}."

  defp detail(%{status: "entregado"}), do: "Gracias por confiar en La Vera Film House."
  defp detail(%{status: "cancelado"}), do: "Si fue un error, pregunta en el café y lo revisamos."

  @impl true
  def render(assigns) do
    assigns = assign(assigns, :reached, reached(assigns.order.status))

    ~H"""
    <div class="min-h-screen bg-base-200 flex flex-col items-center px-4 py-8">
      <div class="w-full max-w-md space-y-4">
        <p class="flex items-center justify-center gap-2 text-sm font-semibold text-base-content/70">
          <.icon name="hero-film" class="size-4" /> La Vera Film House · Café Raíces y Cultura
        </p>

        <.panel class="p-5 space-y-2">
          <p class="text-sm text-base-content/70">Hola, {first_name(@order.customer.name)}</p>
          <h1 class="text-2xl font-bold text-base-content text-balance">{headline(@order)}</h1>
          <p class="text-base-content/80">{detail(@order)}</p>
          <p class="pt-2 text-sm text-base-content/70">
            Bolsa
            <span class="font-mono font-semibold text-base-content tracking-wider">{@order.code}</span>
            · {roll_count(@order.rolls)}
          </p>
        </.panel>

        <.panel :if={@order.status != "cancelado"} class="p-5">
          <ol class="space-y-0">
            <li :for={{{status, label}, i} <- Enum.with_index(steps())} class="flex gap-3">
              <div class="flex flex-col items-center">
                <span class={[
                  "size-7 rounded-full grid place-items-center shrink-0",
                  cond do
                    i < @reached or @order.status == "entregado" -> "bg-primary text-primary-content"
                    i == @reached -> "bg-primary text-primary-content ring-4 ring-primary/20"
                    true -> "bg-base-200 text-base-content/40"
                  end
                ]}>
                  <.icon :if={i <= @reached} name="hero-check" class="size-4" />
                </span>
                <span
                  :if={i < length(steps()) - 1}
                  class={[
                    "w-0.5 flex-1 min-h-6",
                    if(i < @reached, do: "bg-primary", else: "bg-base-300")
                  ]}
                ></span>
              </div>
              <div class="pb-4">
                <p class={["font-medium", if(i > @reached, do: "text-base-content/50")]}>{label}</p>
                <p
                  :if={i <= @reached && step_time(@order, status)}
                  class="text-sm text-base-content/70"
                >
                  {step_time(@order, status)}
                </p>
              </div>
            </li>
          </ol>
        </.panel>

        <.panel :if={match?({:ok, _}, @gallery)} class="p-5 space-y-4">
          <% {:ok, g} = @gallery %>
          <div>
            <h2 class="text-lg font-bold text-base-content">Tus fotos</h2>
            <p class="text-sm text-base-content/70">
              Disponibles hasta el {expires_label(g.gallery.expires_at)}. Después las borramos, así que descárgalas antes.
            </p>
          </div>

          <a
            :for={a <- g.archives}
            href={a.download_url}
            download
            class="btn btn-primary w-full min-h-12 justify-between"
          >
            <span class="flex items-center gap-2 truncate">
              <.icon name="hero-arrow-down-tray" class="size-5 shrink-0" />
              <span class="truncate">Descargar todo ({a.filename})</span>
            </span>
            <span class="text-xs opacity-80 tabular-nums">{megabytes(a.byte_size)}</span>
          </a>

          <ul :if={g.photos != []} class="grid grid-cols-2 gap-2">
            <li :for={p <- g.photos} class="relative">
              <a href={p.view_url} target="_blank" rel="noopener noreferrer" class="block">
                <img
                  src={p.thumb_url}
                  alt={"Foto #{p.filename}"}
                  loading="lazy"
                  class="w-full aspect-[3/2] object-cover rounded-lg bg-base-200"
                />
              </a>
              <a
                href={p.download_url}
                download
                aria-label={"Descargar #{p.filename}"}
                class="absolute bottom-1.5 right-1.5 grid place-items-center size-11 rounded-full bg-base-100/90 text-base-content shadow"
              >
                <.icon name="hero-arrow-down-tray" class="size-5" />
              </a>
            </li>
          </ul>
        </.panel>

        <.panel :if={match?({:expired, _}, @gallery)} class="p-5 space-y-1">
          <h2 class="text-lg font-bold text-base-content">Tus fotos ya no están disponibles</h2>
          <p class="text-sm text-base-content/70">
            El enlace de las fotos duraba 15 días y ya venció. Si las necesitas, pregunta en el café y vemos qué se puede hacer.
          </p>
        </.panel>

        <p :if={!assigns[:current_user]} class="text-center text-sm text-base-content/80">
          ¿Quieres que pasemos por tus rollos la próxima vez?
          <a href="/registro" class="font-semibold text-primary hover:underline">Crea tu cuenta</a>
        </p>

        <p class="text-center text-xs text-base-content/60">
          Esta página se actualiza sola. Guarda este enlace para volver a verla.
        </p>
      </div>
    </div>
    """
  end

  defp steps, do: @steps
end
