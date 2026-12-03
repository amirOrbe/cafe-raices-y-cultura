defmodule CRC.WhatsAppTest do
  use ExUnit.Case, async: false

  alias CRC.WhatsApp

  setup do
    previous = Application.get_env(:crc, :whatsapp)

    Application.put_env(:crc, :whatsapp,
      access_token: "test-token",
      phone_number_id: "123456",
      req_options: [plug: {Req.Test, WhatsApp}]
    )

    on_exit(fn ->
      if previous,
        do: Application.put_env(:crc, :whatsapp, previous),
        else: Application.delete_env(:crc, :whatsapp)
    end)

    :ok
  end

  test "send_template/3 posts a template with body params and returns the message id" do
    Req.Test.stub(WhatsApp, fn conn ->
      assert conn.request_path == "/v25.0/123456/messages"
      assert Plug.Conn.get_req_header(conn, "authorization") == ["Bearer test-token"]

      {:ok, raw, conn} = Plug.Conn.read_body(conn)
      body = Jason.decode!(raw)

      assert body["to"] == "525512345678"
      assert body["type"] == "template"
      assert body["template"]["name"] == "pedido_listo"
      assert body["template"]["language"]["code"] == "es_MX"

      assert body["template"]["components"] == [
               %{"type" => "body", "parameters" => [%{"type" => "text", "text" => "Ana"}]}
             ]

      Req.Test.json(conn, %{"messages" => [%{"id" => "wamid.ABC"}]})
    end)

    assert {:ok, "wamid.ABC"} =
             WhatsApp.send_template("+52 55 1234 5678", "pedido_listo", body_params: ["Ana"])
  end

  test "send_template/3 omits components when there are no params" do
    Req.Test.stub(WhatsApp, fn conn ->
      {:ok, raw, conn} = Plug.Conn.read_body(conn)
      refute Map.has_key?(Jason.decode!(raw)["template"], "components")
      Req.Test.json(conn, %{"messages" => [%{"id" => "wamid.X"}]})
    end)

    assert {:ok, "wamid.X"} =
             WhatsApp.send_template("5512345678", "hello_world", language: "en_US")
  end

  test "returns the API error body on failure" do
    Req.Test.stub(WhatsApp, fn conn ->
      conn
      |> Plug.Conn.put_status(400)
      |> Req.Test.json(%{"error" => %{"message" => "Recipient not in allowed list"}})
    end)

    assert {:error, {400, %{"error" => _}}} = WhatsApp.send_text("5512345678", "hola")
  end

  test "returns an error when config is missing" do
    Application.put_env(:crc, :whatsapp, phone_number_id: "123456")
    assert {:error, {:missing_config, :access_token}} = WhatsApp.send_text("5512345678", "hola")
  end
end
