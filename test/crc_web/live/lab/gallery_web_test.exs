defmodule CRCWeb.Lab.GalleryWebTest do
  # Not async: shares the on-disk test storage with the context tests.
  use CRCWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import CRC.E2EFixtures, only: [create_user: 1, create_customer: 1, auth_conn: 2]

  alias CRC.Lab
  alias CRC.Lab.{Galleries, Storage}
  alias CRC.Lab.Storage.Local

  setup do
    File.rm_rf!(Local.root())
    on_exit(fn -> File.rm_rf!(Local.root()) end)
    :ok
  end

  defp staff, do: create_user(%{role: "empleado", stations: ["sala"]})
  defp miguel, do: create_user(%{role: "lab", stations: []})

  defp order_in_lab do
    customer = create_customer(%{name: "Ana Rollos", email: "ana@test.com"})
    service = Enum.find(Lab.list_services(), &(&1.name == "Revelado"))

    {:ok, o} =
      Lab.create_order(staff(), %{"customer_id" => customer.id}, [
        %{"format" => "35mm", "service_id" => service.id}
      ])

    m = miguel()
    {:ok, o} = Lab.transition(o, "recogido", m)
    {:ok, o} = Lab.transition(o, "en_proceso", m)
    {o, m}
  end

  defp upload(order, user, name, bytes) do
    {:ok, slot} =
      Galleries.upload_slot(order, if(name =~ ".zip", do: "archive", else: "photo"), user)

    Local.put(slot.key, bytes)

    {:ok, file} =
      Galleries.register_file(order, user, %{
        key: slot.key,
        thumb_key: slot.thumb_key,
        filename: name
      })

    file
  end

  describe "public page /rollo/:token" do
    test "is kept out of search engines and does not leak the link", %{conn: conn} do
      {o, _} = order_in_lab()
      conn = get(conn, ~p"/rollo/#{o.tracking_token}")

      assert get_resp_header(conn, "x-robots-tag") == ["noindex, nofollow"]
      assert get_resp_header(conn, "referrer-policy") == ["no-referrer"]
      assert hd(get_resp_header(conn, "cache-control")) =~ "no-store"
    end

    test "shows no photo section until the gallery is published", %{conn: conn} do
      {o, m} = order_in_lab()
      upload(o, m, "a.jpg", "jpg")

      {:ok, _view, html} = live(conn, ~p"/rollo/#{o.tracking_token}")
      refute html =~ "Tus fotos"
    end

    test "shows photos and the download-all button while the link is valid", %{conn: conn} do
      {o, m} = order_in_lab()
      upload(o, m, "a.jpg", "jpg")
      upload(o, m, "todo.zip", "zipzip")
      {:ok, _} = Galleries.publish(o.id, m)

      {:ok, _view, html} = live(conn, ~p"/rollo/#{o.tracking_token}")
      assert html =~ "Tus fotos"
      assert html =~ "Descargar todo (todo.zip)"
      assert html =~ "/dev/lab-storage/"
      refute html =~ "lab/#{o.id}/"
    end

    test "says the photos are gone once the 15 days have passed", %{conn: conn} do
      {o, m} = order_in_lab()
      upload(o, m, "a.jpg", "jpg")
      long_ago = DateTime.add(DateTime.utc_now(), -20 * 86_400)
      {:ok, _} = Galleries.publish(o.id, m, long_ago)

      {:ok, _view, html} = live(conn, ~p"/rollo/#{o.tracking_token}")
      assert html =~ "Tus fotos ya no están disponibles"
      refute html =~ "/dev/lab-storage/"
    end
  end

  describe "upload area on the order screen" do
    test "lab owner sees it", %{conn: conn} do
      {o, m} = order_in_lab()
      {:ok, _view, html} = live(auth_conn(conn, m), ~p"/laboratorio/#{o.id}")
      assert html =~ "Fotos para el cliente"
      assert html =~ "Subir fotos"
    end

    test "counter staff do not", %{conn: conn} do
      {o, _} = order_in_lab()
      {:ok, _view, html} = live(auth_conn(conn, staff()), ~p"/laboratorio/#{o.id}")
      refute html =~ "Fotos para el cliente"
    end

    test "shows a clear message instead of crashing when storage is not configured", %{conn: conn} do
      {o, m} = order_in_lab()
      original = Application.get_env(:crc, :lab_storage)
      Application.delete_env(:crc, :lab_storage)
      on_exit(fn -> Application.put_env(:crc, :lab_storage, original) end)

      {:ok, _view, html} = live(auth_conn(conn, m), ~p"/laboratorio/#{o.id}")
      assert html =~ "El almacenamiento de fotos todavía no está configurado"
      refute html =~ "Subir fotos"
    end
  end

  describe "local dev storage endpoint" do
    test "PUT stores the object and a signed GET returns it with the download name", %{conn: conn} do
      {o, m} = order_in_lab()
      {:ok, slot} = Galleries.upload_slot(o, "archive", m)

      put_conn =
        conn
        |> put_req_header("content-type", "application/octet-stream")
        |> put("/dev/lab-storage/" <> token(slot.url), "hello zip")

      assert response(put_conn, 200)
      assert {:ok, %{size: 9}} = Storage.head(slot.key)

      {:ok, url} = Storage.presign_get(slot.key, filename: "Fotos Ana.zip", ttl: 60)
      get_conn = get(build_conn(), url)

      assert response(get_conn, 200) == "hello zip"

      assert hd(get_resp_header(get_conn, "content-disposition")) =~
               ~s(attachment; filename="Fotos Ana.zip")
    end

    test "rejects tampered, expired and wrong-method tokens", %{conn: conn} do
      {o, m} = order_in_lab()
      {:ok, slot} = Galleries.upload_slot(o, "archive", m)
      Local.put(slot.key, "x")

      assert conn |> get("/dev/lab-storage/not-a-real-token") |> response(403)

      {:ok, expired} = Storage.presign_get(slot.key, ttl: -5)
      assert build_conn() |> get(expired) |> response(403)

      {:ok, get_url} = Storage.presign_get(slot.key, ttl: 60)

      assert build_conn()
             |> put_req_header("content-type", "application/octet-stream")
             |> put(get_url, "overwrite")
             |> response(403)

      assert {:ok, %{size: 1}} = Storage.head(slot.key)
    end
  end

  defp token("/dev/lab-storage/" <> token), do: token
end
