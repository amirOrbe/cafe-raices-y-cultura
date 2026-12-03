defmodule CRCWeb.Lab.GalleryComponent do
  @moduledoc """
  Photo upload and publishing for one lab order (lab owner / admin only).
  Files go from the browser straight to storage (external uploads, see `Uploaders.S3`
  in app.js); this component only mints the URLs, records what arrived and publishes.
  """
  use CRCWeb, :live_component

  import CRCWeb.LabComponents

  alias CRC.Lab.{Galleries, Storage}

  @gigabyte 1_000_000_000

  @impl true
  def update(assigns, socket) do
    first? = not Map.has_key?(socket.assigns, :uploads)

    socket =
      socket
      |> assign(assigns)
      |> assign_new(:error, fn -> nil end)
      |> assign(:configured?, Storage.configured?())
      |> assign(:gallery, Galleries.get_by_order(assigns.order.id))

    {:ok, if(first?, do: allow_uploads(socket), else: socket)}
  end

  defp allow_uploads(socket) do
    socket
    |> allow_upload(:photos,
      accept: Galleries.photo_extensions(),
      max_entries: 200,
      max_file_size: 40_000_000,
      auto_upload: true,
      external: &presign(&1, &2, "photo"),
      progress: &handle_progress/3
    )
    |> allow_upload(:archive,
      accept: Galleries.archive_extensions(),
      max_entries: 3,
      max_file_size: 5 * @gigabyte,
      auto_upload: true,
      external: &presign(&1, &2, "archive"),
      progress: &handle_progress/3
    )
  end

  defp presign(_entry, socket, kind) do
    %{order: order, current_user: user} = socket.assigns

    case Galleries.upload_slot(order, kind, user) do
      {:ok, slot} -> {:ok, Map.put(slot, :uploader, "S3"), socket}
      {:error, reason} -> {:error, %{reason: inspect(reason)}, socket}
    end
  end

  # Fires on every progress tick; at 100% the browser has finished the PUT, so register it.
  defp handle_progress(_name, entry, socket) do
    if entry.done? do
      %{order: order, current_user: user} = socket.assigns

      result =
        consume_uploaded_entry(socket, entry, fn meta ->
          {:ok,
           Galleries.register_file(order, user, %{
             key: meta.key,
             thumb_key: meta.thumb_key,
             filename: entry.client_name
           })}
        end)

      case result do
        {:ok, _file} ->
          {:noreply, refresh(socket)}

        {:error, reason} ->
          {:noreply, assign(socket, :error, error_text(reason, entry.client_name))}
      end
    else
      {:noreply, socket}
    end
  end

  defp refresh(socket) do
    socket
    |> assign(:error, nil)
    |> assign(:gallery, Galleries.get_by_order(socket.assigns.order.id))
  end

  @impl true
  def handle_event("validate", _params, socket), do: {:noreply, socket}

  def handle_event("cancel_entry", %{"ref" => ref, "upload" => upload}, socket) do
    {:noreply, cancel_upload(socket, String.to_existing_atom(upload), ref)}
  end

  def handle_event("delete_file", %{"id" => id}, socket) do
    case Galleries.delete_file(socket.assigns.current_user, String.to_integer(id)) do
      :ok ->
        {:noreply, refresh(socket)}

      {:error, _} ->
        {:noreply, assign(socket, :error, "No se pudo borrar el archivo. Intenta de nuevo.")}
    end
  end

  def handle_event("publish", _params, socket) do
    %{order: order, current_user: user} = socket.assigns

    case Galleries.publish(order.id, user) do
      {:ok, _} -> {:noreply, refresh(socket)}
      {:error, reason} -> {:noreply, assign(socket, :error, publish_error(reason))}
    end
  end

  defp publish_error(:no_files), do: "Sube al menos una foto antes de publicar."
  defp publish_error(:order_not_ready), do: "El pedido todavía no está en proceso."
  defp publish_error(:already_published), do: "Estas fotos ya están publicadas."
  defp publish_error(:purged), do: "Estas fotos ya se borraron."
  defp publish_error(_), do: "No se pudo publicar. Intenta de nuevo."

  defp error_text(:unsupported_type, name),
    do: "#{name}: solo se aceptan fotos JPG y archivos ZIP."

  defp error_text(:object_missing, name),
    do: "#{name}: la subida no terminó. Vuelve a intentarlo."

  defp error_text(:empty_file, name), do: "#{name}: el archivo está vacío."
  defp error_text(_, name), do: "#{name}: no se pudo guardar. Vuelve a intentarlo."

  defp upload_error_text(:too_large), do: "El archivo es demasiado grande."
  defp upload_error_text(:not_accepted), do: "Tipo de archivo no permitido."
  defp upload_error_text(:too_many_files), do: "Son demasiados archivos a la vez."

  defp upload_error_text(:external_client_failure),
    do: "La subida falló. Revisa tu conexión y reintenta."

  defp upload_error_text(_), do: "No se pudo subir."

  defp size_label(bytes) when bytes >= 1_000_000_000,
    do: "#{Float.round(bytes / @gigabyte, 1)} GB"

  defp size_label(bytes), do: "#{Float.round(bytes / 1_000_000, 1)} MB"

  defp photo_count(gallery), do: Enum.count(gallery.files, &(&1.kind == "photo"))

  defp can_publish?(order, gallery),
    do:
      order.status in ~w(en_proceso listo devuelto entregado) and gallery != nil and
        gallery.published_at == nil and gallery.purged_at == nil and gallery.files != []

  defp tracking_url(order), do: CRCWeb.Endpoint.url() <> "/rollo/" <> order.tracking_token

  @impl true
  def render(assigns) do
    ~H"""
    <div id="lab-gallery" class="space-y-3">
      <h2 class="font-semibold">Fotos para el cliente</h2>

      <p :if={!@configured?} class="rounded-lg bg-warning/15 p-3 text-sm">
        El almacenamiento de fotos todavía no está configurado, así que por ahora no se pueden subir archivos.
      </p>

      <div :if={@gallery && @gallery.purged_at} class="text-sm text-base-content/70">
        Las fotos de este pedido ya se borraron (pasaron los 15 días).
      </div>

      <div
        :if={@gallery && @gallery.published_at && !@gallery.purged_at}
        class="rounded-lg bg-success/10 p-3 text-sm space-y-1"
      >
        <p class="font-medium text-success flex items-center gap-1">
          <.icon name="hero-check-circle" class="size-5" /> Publicadas
        </p>
        <p>
          El cliente las ve hasta el {local_time(@gallery.expires_at)}. Después se borran solas.
        </p>
      </div>

      <p :if={@error} role="alert" class="rounded-lg bg-error/10 p-3 text-sm text-error">{@error}</p>

      <form
        :if={@configured? && !(@gallery && @gallery.purged_at)}
        id="lab-upload-form"
        phx-change="validate"
        phx-submit="validate"
        phx-target={@myself}
        class="space-y-3"
      >
        <label
          for={@uploads.photos.ref}
          class="flex flex-col items-center justify-center gap-1 min-h-24 rounded-xl border-2 border-dashed border-base-300 bg-base-100 p-4 text-center cursor-pointer hover:border-primary has-[:focus-visible]:ring-2 has-[:focus-visible]:ring-primary"
        >
          <.icon name="hero-photo" class="size-6 text-base-content/60" />
          <span class="font-medium">Subir fotos (JPG)</span>
          <span class="text-xs text-base-content/70">Elige varias a la vez. Hasta 40 MB cada una.</span>
          <.live_file_input upload={@uploads.photos} class="sr-only" />
        </label>

        <label
          for={@uploads.archive.ref}
          class="flex flex-col items-center justify-center gap-1 min-h-24 rounded-xl border-2 border-dashed border-base-300 bg-base-100 p-4 text-center cursor-pointer hover:border-primary has-[:focus-visible]:ring-2 has-[:focus-visible]:ring-primary"
        >
          <.icon name="hero-archive-box-arrow-down" class="size-6 text-base-content/60" />
          <span class="font-medium">Subir el ZIP con los TIFF</span>
          <span class="text-xs text-base-content/70">
            Es el «descargar todo» del cliente. Hasta 5 GB por archivo. No cierres la pantalla ni dejes que el teléfono se duerma mientras sube.
          </span>
          <.live_file_input upload={@uploads.archive} class="sr-only" />
        </label>

        <ul class="space-y-2">
          <li
            :for={entry <- @uploads.photos.entries ++ @uploads.archive.entries}
            class="rounded-lg bg-base-200 p-2 text-sm"
          >
            <div class="flex items-center justify-between gap-2">
              <span class="truncate">{entry.client_name}</span>
              <button
                type="button"
                phx-click="cancel_entry"
                phx-target={@myself}
                phx-value-ref={entry.ref}
                phx-value-upload={if entry.client_name =~ ~r/\.zip$/i, do: "archive", else: "photos"}
                class="btn btn-ghost btn-sm min-h-11 min-w-11"
                aria-label={"Cancelar #{entry.client_name}"}
              >
                <.icon name="hero-x-mark" class="size-4" />
              </button>
            </div>
            <progress class="progress progress-primary w-full" value={entry.progress} max="100">
              {entry.progress}%
            </progress>
            <p
              :for={
                err <- upload_errors(@uploads.photos, entry) ++ upload_errors(@uploads.archive, entry)
              }
              role="alert"
              class="text-error"
            >
              {upload_error_text(err)}
            </p>
          </li>
        </ul>
      </form>

      <div :if={@gallery && @gallery.files != []} class="space-y-2">
        <p class="text-sm text-base-content/70">
          {photo_count(@gallery)} fotos · {Enum.count(@gallery.files, &(&1.kind == "archive"))} ZIP
        </p>
        <ul class="divide-y divide-base-300 text-sm">
          <li
            :for={f <- Enum.filter(@gallery.files, &(&1.kind == "archive"))}
            class="py-1 flex items-center justify-between gap-2"
          >
            <span class="truncate">{f.filename} · {size_label(f.byte_size)}</span>
            <button
              type="button"
              phx-click="delete_file"
              phx-target={@myself}
              phx-value-id={f.id}
              data-confirm="¿Borrar este archivo? No se puede deshacer."
              class="btn btn-ghost btn-sm min-h-11 text-error"
            >
              Borrar
            </button>
          </li>
        </ul>
      </div>

      <button
        :if={can_publish?(@order, @gallery)}
        type="button"
        phx-click="publish"
        phx-target={@myself}
        phx-disable-with="Publicando…"
        data-confirm="Se publicarán las fotos y le llegará un correo al cliente. Tendrá 15 días para descargarlas. ¿Continuar?"
        class="btn btn-primary h-12 min-h-12 w-full"
      >
        Publicar fotos y avisar al cliente
      </button>

      <p
        :if={
          @gallery && @gallery.files != [] && !@gallery.published_at &&
            @order.status not in ~w(en_proceso listo devuelto entregado)
        }
        class="text-xs text-base-content/70"
      >
        Podrás publicarlas cuando el pedido esté en proceso.
      </p>

      <p class="text-xs text-base-content/60 break-all">Enlace del cliente: {tracking_url(@order)}</p>
    </div>
    """
  end
end
