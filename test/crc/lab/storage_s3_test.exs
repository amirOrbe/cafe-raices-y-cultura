defmodule CRC.Lab.Storage.S3Test do
  use ExUnit.Case, async: true

  alias CRC.Lab.Storage.S3

  # Vectors produced by AWS's own SDK (botocore) with a pinned clock; the first one
  # uses the parameters of the worked example in AWS's SigV4 query-string docs and
  # reproduces its published signature.
  @vectors "test/fixtures/s3_presign_vectors.json" |> File.read!() |> Jason.decode!()

  for vector <- @vectors do
    @vector vector
    test "matches the AWS SDK for #{vector["name"]}" do
      v = @vector
      uri = URI.parse(v["url"])
      endpoint = "#{uri.scheme}://#{host_with_port(uri)}"

      {cfg, key} =
        if v["name"] == "aws_doc_example_get" do
          # virtual-host style: bucket is the first label of the host
          [bucket | rest] = String.split(uri.host, ".")

          {[
             endpoint: "#{uri.scheme}://#{Enum.join(rest, ".")}",
             bucket: bucket,
             addressing: :virtual
           ], String.trim_leading(uri.path, "/")}
        else
          ["", bucket | key_parts] = String.split(uri.path, "/")
          {[endpoint: endpoint, bucket: bucket, addressing: :path], Enum.join(key_parts, "/")}
        end

      cfg =
        Keyword.merge(cfg,
          access_key_id: v["access_key"],
          secret_access_key: v["secret_key"],
          region: v["region"]
        )

      {:ok, now, _} = DateTime.from_iso8601(amz_to_iso(v["amz_date"]))

      extra =
        (uri.query || "")
        |> URI.decode_query()
        |> Enum.to_list()

      url =
        S3.presign_url(cfg, String.to_atom(String.downcase(v["method"])), key,
          now: now,
          ttl: v["expires"],
          query: extra
        )

      assert query_map(url) == query_map(v["expected_url"])
      assert URI.parse(url).path == URI.parse(v["expected_url"]).path
      assert URI.parse(url).host == URI.parse(v["expected_url"]).host
      assert URI.parse(url).port == URI.parse(v["expected_url"]).port
    end
  end

  test "reproduces the signature published in the AWS docs for the worked example" do
    [doc | _] = @vectors

    assert doc["expected_signature"] ==
             "aeeed9bbccd4d02ee5c0109b86d86835f995330da4c265957d157751f604d404"
  end

  test "object keys never carry the original filename, and download names are signed" do
    cfg = [
      endpoint: "https://t3.storage.dev",
      bucket: "crc-lab",
      access_key_id: "AK",
      secret_access_key: "SK",
      region: "auto"
    ]

    key = CRC.Lab.Storage.new_key(7)
    assert key =~ ~r/^lab\/7\/[A-Za-z0-9_-]{22}$/

    url = S3.presign_url(cfg, :get, key, filename: "Fotos Valentina ñ.zip", ttl: 600)
    q = query_map(url)

    assert q["response-content-disposition"] =~ "attachment"
    assert q["response-content-disposition"] =~ "filename*=UTF-8''Fotos%20Valentina%20%C3%B1.zip"
    assert q["X-Amz-Expires"] == "600"
    assert q["X-Amz-SignedHeaders"] == "host"
    refute url =~ "Valentina/"
  end

  defp host_with_port(%URI{host: h, port: p, scheme: s}) do
    if (s == "https" and p == 443) or (s == "http" and p == 80), do: h, else: "#{h}:#{p}"
  end

  defp amz_to_iso(
         <<y::binary-4, m::binary-2, d::binary-2, "T", hh::binary-2, mm::binary-2, ss::binary-2,
           "Z">>
       ),
       do: "#{y}-#{m}-#{d}T#{hh}:#{mm}:#{ss}Z"

  defp query_map(url), do: url |> URI.parse() |> Map.fetch!(:query) |> URI.decode_query()
end
