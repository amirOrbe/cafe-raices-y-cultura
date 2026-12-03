defmodule CRC.Lab.Storage.Local do
  @moduledoc """
  Disk-backed storage for development and tests (config `root:`). Presigned URLs
  are same-origin paths handled by `CRCWeb.LabStorageController`, signed with
  `Phoenix.Token`, so the browser flow (direct PUT with progress, signed GET with
  download names) behaves like the real S3 adapter and needs no CORS.
  """
  @behaviour CRC.Lab.Storage

  @salt "lab_storage"
  @key_format ~r/\Alab\/\d+\/[A-Za-z0-9_-]+\z/

  @impl true
  def presign(method, key, opts \\ []) do
    if valid_key?(key) do
      ttl = Keyword.get(opts, :ttl, 900)

      payload = %{
        m: method |> to_string() |> String.upcase(),
        k: key,
        exp: System.os_time(:second) + ttl,
        filename: opts[:filename],
        content_type: opts[:content_type],
        inline: opts[:inline] || false
      }

      {:ok, "/dev/lab-storage/" <> Phoenix.Token.sign(CRCWeb.Endpoint, @salt, payload)}
    else
      {:error, :invalid_key}
    end
  end

  @impl true
  def head(key) do
    with true <- valid_key?(key),
         {:ok, %File.Stat{size: size, type: :regular}} <- File.stat(path(key)) do
      {:ok, %{size: size}}
    else
      _ -> :not_found
    end
  end

  @impl true
  def delete(key) do
    with true <- valid_key?(key) do
      case File.rm(path(key)) do
        ok when ok in [:ok, {:error, :enoent}] -> :ok
        {:error, reason} -> {:error, reason}
      end
    else
      _ -> {:error, :invalid_key}
    end
  end

  @doc "Verifies a token from a URL minted by `presign/3`. Returns the payload or an error."
  def verify(token) do
    with {:ok, payload} <-
           Phoenix.Token.verify(CRCWeb.Endpoint, @salt, token, max_age: :infinity),
         true <- payload.exp > System.os_time(:second) do
      {:ok, payload}
    else
      _ -> {:error, :invalid}
    end
  end

  @doc "Filesystem path of an object (the key is validated: no traversal)."
  def path(key), do: Path.join(root(), key)

  @doc "Test/dev helper: writes an object directly."
  def put(key, binary) do
    true = valid_key?(key)
    File.mkdir_p!(Path.dirname(path(key)))
    File.write!(path(key), binary)
  end

  def root, do: Keyword.fetch!(CRC.Lab.Storage.config(), :root)

  defp valid_key?(key), do: is_binary(key) and Regex.match?(@key_format, key)
end
