defmodule CRC.Lab.Storage do
  @moduledoc """
  Where La Vera's photo files live. Objects are private; the browser only ever
  talks to storage through short-lived presigned URLs minted here.

  Adapters (config `:lab_storage`, or env vars in production):

    * `CRC.Lab.Storage.S3`    — any S3-compatible service (Tigris, R2, MinIO, AWS)
    * `CRC.Lab.Storage.Local` — files on disk, for development and tests

  With nothing configured every call returns `{:error, :not_configured}` so the
  rest of the lab keeps working and the upload area explains what is missing.
  """

  @type key :: String.t()

  @callback presign(method :: :get | :put | :head | :delete, key, keyword()) ::
              {:ok, String.t()} | {:error, term()}
  @callback head(key) :: {:ok, %{size: non_neg_integer()}} | :not_found | {:error, term()}
  @callback delete(key) :: :ok | {:error, term()}

  # Env vars `fly storage create` sets on the app (verified in Fly/Tigris docs, Dec 2026).
  @env_vars ~w(BUCKET_NAME AWS_ENDPOINT_URL_S3 AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY)

  @doc "Resolved configuration, or `nil` when no storage is set up."
  def config do
    case Application.get_env(:crc, :lab_storage) do
      cfg when is_list(cfg) -> cfg
      nil -> from_env()
    end
  end

  defp from_env do
    env = Map.new(@env_vars, &{&1, System.get_env(&1)})

    if Enum.all?(env, fn {_k, v} -> v not in [nil, ""] end) do
      [
        adapter: CRC.Lab.Storage.S3,
        endpoint: env["AWS_ENDPOINT_URL_S3"],
        bucket: env["BUCKET_NAME"],
        access_key_id: env["AWS_ACCESS_KEY_ID"],
        secret_access_key: env["AWS_SECRET_ACCESS_KEY"],
        region: System.get_env("AWS_REGION") || "auto",
        addressing: addressing()
      ]
    end
  end

  defp addressing do
    if System.get_env("LAB_STORAGE_ADDRESSING") == "virtual", do: :virtual, else: :path
  end

  def configured?, do: not is_nil(config())

  defp adapter do
    case config() do
      nil -> nil
      cfg -> cfg[:adapter]
    end
  end

  @doc "Presigned PUT URL for a browser upload. `:ttl` seconds (default 900)."
  def presign_put(key, opts \\ []), do: call(:presign, [:put, key, opts])

  @doc """
  Presigned GET URL. Options: `:ttl` (seconds), `:filename` (forces a download with
  that name), `:content_type`, `:inline` (show in the browser).
  """
  def presign_get(key, opts \\ []), do: call(:presign, [:get, key, opts])

  def head(key), do: call(:head, [key])
  def delete(key), do: call(:delete, [key])

  defp call(fun, args) do
    case adapter() do
      nil -> {:error, :not_configured}
      mod -> apply(mod, fun, args)
    end
  end

  @doc "Random, ASCII-only object key for an order: filenames never reach the key."
  def new_key(order_id) do
    random = :crypto.strong_rand_bytes(16) |> Base.url_encode64(padding: false)
    "lab/#{order_id}/#{random}"
  end

  @doc "Header value that makes a browser save the object under `filename`."
  def attachment_disposition(filename) do
    safe = filename |> String.replace(~r/[\r\n"\\]/, "_")

    ~s(attachment; filename="#{ascii_fallback(safe)}"; filename*=UTF-8''#{URI.encode(safe, &URI.char_unreserved?/1)})
  end

  defp ascii_fallback(name), do: String.replace(name, ~r/[^\x20-\x7E]/, "_")
end
