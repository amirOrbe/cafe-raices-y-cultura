defmodule CRC.Lab.Storage.S3 do
  @moduledoc """
  S3-compatible storage with hand-rolled AWS Signature V4 *query* signing (no
  extra dependencies). One signer covers all four verbs: GET/PUT URLs go to the
  browser, HEAD/DELETE are called from the server with `Req`.

  The signer is pinned by `test/fixtures/s3_presign_vectors.json`, generated with
  AWS's own SDK (botocore) — including AWS's published worked example.

  Config keys: `:endpoint`, `:bucket`, `:access_key_id`, `:secret_access_key`,
  `:region` (default "auto"), `:addressing` (`:path` default, or `:virtual`).
  """
  @behaviour CRC.Lab.Storage

  require Logger

  @algorithm "AWS4-HMAC-SHA256"

  # ---------------------------------------------------------------------------
  # Behaviour
  # ---------------------------------------------------------------------------

  @impl true
  def presign(method, key, opts \\ []) do
    {:ok, presign_url(CRC.Lab.Storage.config(), method, key, opts)}
  end

  @impl true
  def head(key) do
    {:ok, url} = presign(:head, key, ttl: 60)

    case Req.head(url, retry: false, receive_timeout: 15_000) do
      {:ok, %{status: 200, headers: headers}} -> {:ok, %{size: content_length(headers)}}
      {:ok, %{status: s}} when s in [403, 404] -> :not_found
      {:ok, %{status: s}} -> {:error, {:http, s}}
      {:error, reason} -> {:error, reason}
    end
  end

  @impl true
  def delete(key) do
    {:ok, url} = presign(:delete, key, ttl: 60)

    case Req.delete(url, retry: false, receive_timeout: 15_000) do
      {:ok, %{status: s}} when s in [200, 204, 404] -> :ok
      {:ok, %{status: s}} -> {:error, {:http, s}}
      {:error, reason} -> {:error, reason}
    end
  end

  defp content_length(headers) do
    headers
    |> Enum.find_value(0, fn {k, v} ->
      if String.downcase(k) == "content-length",
        do: v |> List.wrap() |> hd() |> String.to_integer()
    end)
  end

  # ---------------------------------------------------------------------------
  # Signer (pure: pass `now:` to pin the clock in tests)
  # ---------------------------------------------------------------------------

  @doc """
  Builds a presigned URL. Options: `:ttl` seconds (default 900), `:now`,
  `:query` (extra signed query pairs), `:filename` / `:content_type` / `:inline`
  (turned into signed `response-*` overrides for GET).
  """
  def presign_url(cfg, method, key, opts \\ []) do
    now = Keyword.get(opts, :now) || DateTime.utc_now()
    ttl = Keyword.get(opts, :ttl, 900)
    region = cfg[:region] || "auto"
    amz_date = Calendar.strftime(now, "%Y%m%dT%H%M%SZ")
    date = String.slice(amz_date, 0, 8)
    scope = "#{date}/#{region}/s3/aws4_request"

    {host, path} = host_and_path(cfg, key)

    params =
      [
        {"X-Amz-Algorithm", @algorithm},
        {"X-Amz-Credential", "#{cfg[:access_key_id]}/#{scope}"},
        {"X-Amz-Date", amz_date},
        {"X-Amz-Expires", Integer.to_string(ttl)},
        {"X-Amz-SignedHeaders", "host"}
      ] ++ response_overrides(opts) ++ Keyword.get(opts, :query, [])

    canonical_query = canonical_query(params)

    canonical_request =
      Enum.join(
        [
          method |> to_string() |> String.upcase(),
          canonical_path(path),
          canonical_query,
          "host:#{host}\n",
          "host",
          "UNSIGNED-PAYLOAD"
        ],
        "\n"
      )

    string_to_sign =
      Enum.join(
        [@algorithm, amz_date, scope, hex(:crypto.hash(:sha256, canonical_request))],
        "\n"
      )

    signature =
      cfg[:secret_access_key]
      |> signing_key(date, region)
      |> hmac(string_to_sign)
      |> hex()

    "#{scheme(cfg)}://#{host}#{canonical_path(path)}?#{canonical_query}&X-Amz-Signature=#{signature}"
  end

  defp response_overrides(opts) do
    disposition =
      cond do
        opts[:filename] ->
          [
            {"response-content-disposition",
             CRC.Lab.Storage.attachment_disposition(opts[:filename])}
          ]

        opts[:inline] ->
          [{"response-content-disposition", "inline"}]

        true ->
          []
      end

    type = if opts[:content_type], do: [{"response-content-type", opts[:content_type]}], else: []
    disposition ++ type
  end

  defp host_and_path(cfg, key) do
    %URI{host: endpoint_host, port: port, scheme: scheme} = URI.parse(cfg[:endpoint])

    port_suffix =
      if port in [nil, 80, 443] or default_port?(scheme, port), do: "", else: ":#{port}"

    case cfg[:addressing] || :path do
      :virtual -> {"#{cfg[:bucket]}.#{endpoint_host}#{port_suffix}", "/" <> key}
      :path -> {"#{endpoint_host}#{port_suffix}", "/#{cfg[:bucket]}/#{key}"}
    end
  end

  defp default_port?("https", 443), do: true
  defp default_port?("http", 80), do: true
  defp default_port?(_, _), do: false

  defp scheme(cfg), do: URI.parse(cfg[:endpoint]).scheme || "https"

  # Each path segment percent-encoded once (S3 rules); slashes stay.
  defp canonical_path(path) do
    path |> String.split("/") |> Enum.map_join("/", &uri_encode/1)
  end

  defp canonical_query(params) do
    params
    |> Enum.map(fn {k, v} -> {uri_encode(k), uri_encode(to_string(v))} end)
    |> Enum.sort()
    |> Enum.map_join("&", fn {k, v} -> "#{k}=#{v}" end)
  end

  # RFC 3986 unreserved characters only; everything else (space, ñ, quotes, comma…) is %XX.
  defp uri_encode(string), do: URI.encode(string, &URI.char_unreserved?/1)

  defp signing_key(secret, date, region) do
    ("AWS4" <> secret) |> hmac(date) |> hmac(region) |> hmac("s3") |> hmac("aws4_request")
  end

  defp hmac(key, data), do: :crypto.mac(:hmac, :sha256, key, data)
  defp hex(bin), do: Base.encode16(bin, case: :lower)
end
