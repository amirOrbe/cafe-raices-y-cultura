defmodule CRCWeb.Lab.ServicesLive do
  @moduledoc "Price list of La Vera Film House. Only the lab owner and admins may edit it."
  use CRCWeb, :live_view

  import CRCWeb.LabComponents, only: [money: 1]

  alias CRC.Lab
  alias CRC.Lab.Service

  @impl true
  def mount(_params, _session, socket) do
    if Lab.lab_manager?(socket.assigns.current_user) do
      {:ok,
       socket
       |> assign(:page_title, "Servicios y precios")
       |> assign(:new_form, new_form())
       |> load()}
    else
      {:ok,
       socket
       |> put_flash(:error, "Solo Miguel o un administrador puede cambiar los precios.")
       |> push_navigate(to: "/laboratorio")}
    end
  end

  defp load(socket) do
    services = Lab.list_services()

    socket
    |> assign(:services, Enum.filter(services, &(&1.kind == "service")))
    |> assign(:extras, Enum.filter(services, &(&1.kind == "extra")))
    |> assign(:row_errors, %{})
  end

  defp new_form, do: to_form(Lab.change_service(%Service{}, %{kind: "service"}), as: :new)

  @impl true
  def handle_event("save_row", %{"service_id" => id, "row" => params}, socket) do
    service = Lab.get_service!(id)
    params = Map.put_new(params, "active", "false")

    case Lab.update_service(service, params) do
      {:ok, _} ->
        {:noreply, socket |> put_flash(:info, "Precio guardado.") |> load()}

      {:error, cs} ->
        {:noreply, assign(socket, :row_errors, Map.put(%{}, service.id, first_error(cs)))}
    end
  end

  def handle_event("create", %{"new" => params}, socket) do
    case Lab.create_service(params) do
      {:ok, _} ->
        {:noreply,
         socket
         |> assign(:new_form, new_form())
         |> put_flash(:info, "Servicio agregado.")
         |> load()}

      {:error, cs} ->
        {:noreply, assign(socket, :new_form, to_form(%{cs | action: :insert}, as: :new))}
    end
  end

  defp first_error(cs) do
    case Ecto.Changeset.traverse_errors(cs, fn {m, _} -> m end) |> Enum.to_list() do
      [{_, [msg | _]} | _] -> msg
      _ -> "No se pudo guardar."
    end
  end

  attr :service, :map, required: true
  attr :error, :string, default: nil

  defp row(assigns) do
    ~H"""
    <form
      id={"service-#{@service.id}"}
      phx-submit="save_row"
      class="py-3 space-y-2"
    >
      <input type="hidden" name="service_id" value={@service.id} />
      <div class="grid grid-cols-1 sm:grid-cols-[1fr_8rem_auto] gap-2 items-end">
        <label class="form-control w-full">
          <span class="label-text text-xs text-base-content/70 mb-1">Nombre</span>
          <input
            type="text"
            name="row[name]"
            value={@service.name}
            class="input input-bordered h-11 w-full"
          />
        </label>
        <label class="form-control w-full">
          <span class="label-text text-xs text-base-content/70 mb-1">
            {if @service.needs_quote, do: "Se cotiza", else: "Precio (MXN)"}
          </span>
          <input
            :if={!@service.needs_quote}
            type="number"
            min="0"
            step="1"
            name="row[price]"
            value={@service.price && Decimal.round(@service.price, 0)}
            class="input input-bordered h-11 w-full tabular-nums"
          />
          <span :if={@service.needs_quote} class="h-11 flex items-center text-sm text-base-content/70">
            precio por pedido
          </span>
        </label>
        <div class="flex items-center gap-3">
          <label class="flex items-center gap-2 min-h-11 cursor-pointer">
            <input
              type="checkbox"
              name="row[active]"
              value="true"
              checked={@service.active}
              class="checkbox checkbox-primary checkbox-sm"
            />
            <span class="text-sm">Activo</span>
          </label>
          <button type="submit" class="btn btn-primary h-11 min-h-11">Guardar</button>
        </div>
      </div>
      <p :if={@error} role="alert" class="text-sm text-error">{@error}</p>
    </form>
    """
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="max-w-3xl mx-auto space-y-4">
      <div>
        <h1 class="text-xl font-bold">Servicios y precios</h1>
        <p class="text-sm text-base-content/70 mt-1">
          Un cambio de precio aplica a los pedidos nuevos; los que ya se registraron conservan su precio.
        </p>
      </div>

      <.panel class="p-4 sm:p-5">
        <h2 class="font-semibold">Servicios</h2>
        <div class="divide-y divide-base-300">
          <.row :for={s <- @services} service={s} error={@row_errors[s.id]} />
        </div>
      </.panel>

      <.panel class="p-4 sm:p-5">
        <h2 class="font-semibold">Extras (se suman al servicio)</h2>
        <div class="divide-y divide-base-300">
          <.row :for={s <- @extras} service={s} error={@row_errors[s.id]} />
        </div>
      </.panel>

      <.panel class="p-4 sm:p-5">
        <h2 class="font-semibold mb-3">Agregar un servicio</h2>
        <.form
          for={@new_form}
          id="new-service"
          phx-submit="create"
          class="grid grid-cols-1 sm:grid-cols-[1fr_9rem_8rem_auto] gap-2 items-end"
        >
          <.input field={@new_form[:name]} label="Nombre" />
          <.input
            field={@new_form[:kind]}
            type="select"
            label="Tipo"
            options={[{"Servicio", "service"}, {"Extra", "extra"}]}
          />
          <.input field={@new_form[:price]} type="number" label="Precio (MXN)" min="0" step="1" />
          <button type="submit" class="btn btn-primary h-11 min-h-11 mb-2">Agregar</button>
        </.form>
        <p class="text-xs text-base-content/70">
          Ejemplo de precio actual de Revelado: {money(Decimal.new(100))}
        </p>
      </.panel>
    </div>
    """
  end
end
