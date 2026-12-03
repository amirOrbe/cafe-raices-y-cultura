defmodule CRC.Lab.Galleries do
  @moduledoc """
  Photos for lab orders: uploads, publishing, the customer-facing view and cleanup.

  Rules worth knowing:

    * The customer link is valid from `published_at` until `expires_at`
      (#{15} days). **Validity is decided here, on every read** — never by whether
      the cleanup job has run yet.
    * Objects are private. Every URL handed out is presigned and lives at most one
      hour (less when the gallery is about to expire).
    * Object keys are random; original filenames only live in the database and
      reach the browser through a signed download name.
    * Only the lab owner or an admin may upload, delete or publish.
  """

  import Ecto.Query, warn: false

  require Logger

  alias CRC.{Lab, Repo}
  alias CRC.Accounts.User
  alias CRC.Lab.{Gallery, Notifier, Order, Storage, StoredFile}

  @retention_days 15
  @reminder_days_before 3
  @draft_days 30
  @max_url_ttl 3600
  @publishable_statuses ~w(en_proceso listo devuelto entregado)

  @photo_ext ~w(.jpg .jpeg)
  @archive_ext ~w(.zip)

  def retention_days, do: @retention_days
  def photo_extensions, do: @photo_ext
  def archive_extensions, do: @archive_ext

  # ---------------------------------------------------------------------------
  # Pure rules
  # ---------------------------------------------------------------------------

  @doc "Whether the customer may see the gallery right now."
  def visible?(
        %Gallery{published_at: %DateTime{}, expires_at: %DateTime{} = e, purged_at: nil},
        now
      ),
      do: DateTime.compare(e, now) == :gt

  def visible?(_, _), do: false

  def expires_at_for(%DateTime{} = published_at),
    do:
      published_at
      |> DateTime.add(@retention_days * 86_400, :second)
      |> DateTime.truncate(:second)

  @doc "Lifetime of a presigned GET: at most an hour, never beyond the gallery's expiry."
  def url_ttl(%Gallery{expires_at: expires_at}, now) do
    expires_at |> DateTime.diff(now) |> min(@max_url_ttl) |> max(1)
  end

  def kind_for(filename) do
    ext = filename |> Path.extname() |> String.downcase()

    cond do
      ext in @photo_ext -> {:ok, "photo"}
      ext in @archive_ext -> {:ok, "archive"}
      true -> {:error, :unsupported_type}
    end
  end

  # ---------------------------------------------------------------------------
  # Queries
  # ---------------------------------------------------------------------------

  def get_by_order(order_id) do
    files = from(f in StoredFile, order_by: [asc: f.position, asc: f.id])

    Gallery
    |> Repo.get_by(lab_order_id: order_id)
    |> Repo.preload(files: files)
  end

  defp get_or_create(order_id) do
    Repo.insert!(%Gallery{lab_order_id: order_id},
      on_conflict: :nothing,
      conflict_target: :lab_order_id
    )

    Repo.get_by!(Gallery, lab_order_id: order_id)
  end

  # ---------------------------------------------------------------------------
  # Uploading (lab owner / admin)
  # ---------------------------------------------------------------------------

  @doc """
  Mints the presigned PUT URLs for one browser upload. Photos also get a second
  URL for the thumbnail the browser generates.
  """
  def upload_slot(%Order{id: order_id}, kind, %User{} = user) when kind in ~w(photo archive) do
    with :ok <- authorize(user) do
      key = Storage.new_key(order_id)
      thumb_key = if kind == "photo", do: key <> "-t"

      with {:ok, url} <- Storage.presign_put(key, ttl: 6 * 3600),
           {:ok, thumb_url} <- presign_thumb(thumb_key) do
        {:ok, %{key: key, url: url, thumb_key: thumb_key, thumb_url: thumb_url}}
      end
    end
  end

  defp presign_thumb(nil), do: {:ok, nil}
  defp presign_thumb(key), do: Storage.presign_put(key, ttl: 6 * 3600)

  @doc """
  Records an uploaded object. Storage is asked for the real size (a presigned PUT
  has no size limit, so this check is the only one): objects that are not there
  are refused.
  """
  def register_file(%Order{id: order_id}, %User{} = user, attrs) do
    %{key: key, filename: filename} = attrs
    thumb_key = attrs[:thumb_key]

    with :ok <- authorize(user),
         {:ok, kind} <- kind_for(filename),
         :ok <- check_key(key, order_id),
         {:ok, %{size: size}} <- head(key),
         true <- size > 0 || {:error, :empty_file} do
      gallery = get_or_create(order_id)

      if gallery.purged_at do
        {:error, :purged}
      else
        position =
          Repo.aggregate(from(f in StoredFile, where: f.lab_gallery_id == ^gallery.id), :count)

        file =
          Repo.insert!(%StoredFile{
            lab_gallery_id: gallery.id,
            kind: kind,
            key: key,
            thumb_key: existing_thumb(thumb_key, order_id),
            filename: filename |> Path.basename() |> String.slice(0, 200),
            content_type: if(kind == "photo", do: "image/jpeg", else: "application/zip"),
            byte_size: size,
            position: position
          })

        broadcast(order_id)
        {:ok, file}
      end
    end
  end

  defp head(key) do
    case Storage.head(key) do
      {:ok, _} = ok -> ok
      :not_found -> {:error, :object_missing}
      {:error, _} = err -> err
    end
  end

  defp existing_thumb(nil, _order_id), do: nil

  defp existing_thumb(key, order_id) do
    with :ok <- check_key(key, order_id), {:ok, %{size: s}} when s > 0 <- Storage.head(key) do
      key
    else
      _ -> nil
    end
  end

  defp check_key(key, order_id) do
    if is_binary(key) and String.starts_with?(key, "lab/#{order_id}/"),
      do: :ok,
      else: {:error, :invalid_key}
  end

  @doc "Deletes a file from storage and the database (lab owner / admin)."
  def delete_file(%User{} = user, file_id) do
    with :ok <- authorize(user),
         %StoredFile{} = file <- Repo.get(StoredFile, file_id) |> Repo.preload(:gallery),
         :ok <- delete_objects(file) do
      Repo.delete!(file)
      broadcast(file.gallery.lab_order_id)
      :ok
    else
      nil -> {:error, :not_found}
      {:error, _} = err -> err
    end
  end

  defp delete_objects(%StoredFile{key: key, thumb_key: thumb}) do
    [key, thumb]
    |> Enum.reject(&is_nil/1)
    |> Enum.reduce_while(:ok, fn k, :ok ->
      case Storage.delete(k) do
        :ok -> {:cont, :ok}
        {:error, _} = err -> {:halt, err}
      end
    end)
  end

  # ---------------------------------------------------------------------------
  # Publishing
  # ---------------------------------------------------------------------------

  @doc """
  Makes the gallery visible to the customer for #{@retention_days} days, moves the
  order to `listo` when it is still `en_proceso`, and emails the customer.
  Scans may be published after the negatives are back, so the order may already
  be `devuelto` or `entregado`.
  """
  def publish(order_id, %User{} = user, now \\ DateTime.utc_now()) do
    now = DateTime.truncate(now, :second)
    order = Repo.get!(Order, order_id)

    with :ok <- authorize(user),
         true <- order.status in @publishable_statuses || {:error, :order_not_ready},
         %Gallery{} = gallery <- get_by_order(order_id) || {:error, :no_files},
         true <- gallery.files != [] || {:error, :no_files},
         true <- is_nil(gallery.purged_at) || {:error, :purged},
         true <- is_nil(gallery.published_at) || {:error, :already_published} do
      gallery =
        gallery
        |> Ecto.Changeset.change(published_at: now, expires_at: expires_at_for(now))
        |> Repo.update!()

      if order.status == "en_proceso", do: Lab.transition(order, "listo", user)

      Notifier.notify_gallery(order_id, :ready)
      broadcast(order_id)
      {:ok, gallery}
    else
      {:error, _} = err -> err
      nil -> {:error, :no_files}
    end
  end

  # ---------------------------------------------------------------------------
  # Customer view
  # ---------------------------------------------------------------------------

  @doc """
  What the public page shows: `:none` (nothing published), `{:expired, gallery}`,
  or `{:ok, view}` with presigned URLs. Validity is checked here against `now`.
  """
  def public_view(order_id, now \\ DateTime.utc_now()) do
    case get_by_order(order_id) do
      nil ->
        :none

      %Gallery{published_at: nil} ->
        :none

      gallery ->
        if visible?(gallery, now), do: build_view(gallery, now), else: {:expired, gallery}
    end
  end

  defp build_view(gallery, now) do
    ttl = url_ttl(gallery, now)

    with {:ok, photos} <- map_files(gallery.files, "photo", &photo_entry(&1, ttl)),
         {:ok, archives} <- map_files(gallery.files, "archive", &archive_entry(&1, ttl)) do
      {:ok, %{gallery: gallery, photos: photos, archives: archives}}
    else
      {:error, _} -> :none
    end
  end

  defp map_files(files, kind, fun) do
    files
    |> Enum.filter(&(&1.kind == kind))
    |> Enum.reduce_while({:ok, []}, fn f, {:ok, acc} ->
      case fun.(f) do
        {:ok, entry} -> {:cont, {:ok, [entry | acc]}}
        {:error, _} = err -> {:halt, err}
      end
    end)
    |> case do
      {:ok, list} -> {:ok, Enum.reverse(list)}
      err -> err
    end
  end

  defp photo_entry(f, ttl) do
    with {:ok, thumb} <-
           Storage.presign_get(f.thumb_key || f.key,
             ttl: ttl,
             inline: true,
             content_type: f.content_type
           ),
         {:ok, view} <-
           Storage.presign_get(f.key, ttl: ttl, inline: true, content_type: f.content_type),
         {:ok, download} <- Storage.presign_get(f.key, ttl: ttl, filename: f.filename) do
      {:ok,
       %{id: f.id, filename: f.filename, thumb_url: thumb, view_url: view, download_url: download}}
    end
  end

  defp archive_entry(f, ttl) do
    with {:ok, download} <- Storage.presign_get(f.key, ttl: ttl, filename: f.filename) do
      {:ok, %{id: f.id, filename: f.filename, byte_size: f.byte_size, download_url: download}}
    end
  end

  # ---------------------------------------------------------------------------
  # Maintenance (called by the janitor; idempotent, safe to run any time)
  # ---------------------------------------------------------------------------

  @doc """
  Reminds customers three days before expiry and deletes what has expired.
  Returns counts. Validity never depends on this having run (see `public_view/2`).
  """
  def run_maintenance(now \\ DateTime.utc_now()) do
    now = DateTime.truncate(now, :second)

    purged = now |> purge_candidates() |> Enum.count(&(purge(&1) == :ok))
    reminded = now |> reminder_candidates() |> Enum.count(&remind(&1, now))

    %{purged: purged, reminded: reminded}
  end

  def purge_candidates(now) do
    draft_cutoff = DateTime.add(now, -@draft_days * 86_400, :second)

    from(g in Gallery,
      where: is_nil(g.purged_at),
      where:
        (not is_nil(g.expires_at) and g.expires_at <= ^now) or
          (is_nil(g.published_at) and g.inserted_at <= ^draft_cutoff)
    )
    |> Repo.all()
  end

  def reminder_candidates(now) do
    cutoff = DateTime.add(now, @reminder_days_before * 86_400, :second)

    from(g in Gallery,
      where: not is_nil(g.published_at) and is_nil(g.reminded_at) and is_nil(g.purged_at),
      where: g.expires_at > ^now and g.expires_at <= ^cutoff
    )
    |> Repo.all()
  end

  @doc """
  Deletes every object of the gallery. A missing object counts as deleted; the
  gallery is marked purged only when all deletions succeeded.
  """
  def purge(%Gallery{} = gallery) do
    if Storage.configured?() do
      files = Repo.all(from f in StoredFile, where: f.lab_gallery_id == ^gallery.id)

      if Enum.all?(files, &(delete_objects(&1) == :ok)) do
        now = DateTime.utc_now() |> DateTime.truncate(:second)

        Repo.transaction(fn ->
          Repo.delete_all(from f in StoredFile, where: f.lab_gallery_id == ^gallery.id)
          gallery |> Ecto.Changeset.change(purged_at: now) |> Repo.update!()
        end)

        broadcast(gallery.lab_order_id)
        :ok
      else
        Logger.error("Lab gallery #{gallery.id}: some objects could not be deleted; will retry")
        {:error, :partial}
      end
    else
      {:error, :not_configured}
    end
  end

  # Claim first, send second: two runs can never email the same reminder twice.
  defp remind(%Gallery{id: id, lab_order_id: order_id}, now) do
    {claimed, _} =
      from(g in Gallery, where: g.id == ^id and is_nil(g.reminded_at))
      |> Repo.update_all(set: [reminded_at: now])

    if claimed == 1, do: Notifier.notify_gallery(order_id, :reminder)
    claimed == 1
  end

  # ---------------------------------------------------------------------------
  # Helpers
  # ---------------------------------------------------------------------------

  defp authorize(user), do: if(Lab.lab_manager?(user), do: :ok, else: {:error, :forbidden})

  defp broadcast(order_id),
    do: Phoenix.PubSub.broadcast(CRC.PubSub, "lab", {:lab_order_updated, order_id})
end
