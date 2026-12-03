defmodule CRCWeb.LabStorageController do
  @moduledoc """
  Development-only stand-in for the S3 endpoint (see `CRC.Lab.Storage.Local`).
  Mounted only when `:dev_routes` is on; production uses the real bucket.
  """
  use CRCWeb, :controller

  alias CRC.Lab.Storage.Local

  def object(conn, %{"token" => token}) do
    with {:ok, payload} <- Local.verify(token),
         true <- payload.m == conn.method do
      handle(conn, payload)
    else
      _ -> send_resp(conn, 403, "forbidden")
    end
  end

  defp handle(conn, %{m: "PUT", k: key}) do
    path = Local.path(key)
    File.mkdir_p!(Path.dirname(path))
    file = File.open!(path, [:write, :binary])

    try do
      conn = stream_body(conn, file)
      send_resp(conn, 200, "")
    after
      File.close(file)
    end
  end

  defp handle(conn, %{m: "GET", k: key} = payload) do
    path = Local.path(key)

    if File.regular?(path) do
      conn
      |> put_resp_content_type(payload.content_type || "application/octet-stream", nil)
      |> put_resp_header("content-disposition", disposition(payload))
      |> send_file(200, path)
    else
      send_resp(conn, 404, "not found")
    end
  end

  defp handle(conn, _), do: send_resp(conn, 405, "method not allowed")

  defp stream_body(conn, file) do
    case read_body(conn, length: 4_000_000, read_length: 1_000_000) do
      {:ok, chunk, conn} ->
        IO.binwrite(file, chunk)
        conn

      {:more, chunk, conn} ->
        IO.binwrite(file, chunk)
        stream_body(conn, file)

      {:error, _} ->
        conn
    end
  end

  defp disposition(%{filename: name}) when is_binary(name),
    do: CRC.Lab.Storage.attachment_disposition(name)

  defp disposition(%{inline: true}), do: "inline"
  defp disposition(_), do: "inline"
end
