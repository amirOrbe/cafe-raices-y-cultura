defmodule CRC.Lab.GalleriesTest do
  # Not async: uses the shared on-disk test storage and the global lab_notifications mode.
  use CRC.DataCase, async: false

  import Swoosh.TestAssertions
  import CRC.E2EFixtures, only: [create_user: 1, create_customer: 1]

  alias CRC.Lab
  alias CRC.Lab.{Galleries, Gallery, Storage, StoredFile}
  alias CRC.Lab.Storage.Local

  setup do
    File.rm_rf!(Local.root())
    on_exit(fn -> File.rm_rf!(Local.root()) end)
    Process.put(:lab_notifications, :sync)
    :ok
  end

  defp staff, do: create_user(%{role: "empleado", stations: ["sala"]})
  defp miguel, do: create_user(%{role: "lab", stations: []})
  defp service(name), do: Enum.find(Lab.list_services(), &(&1.name =~ name))

  # Status e-mails are muted while the order is built, so each test sees only what it triggers.
  defp order(status \\ "en_proceso") do
    Process.put(:lab_notifications, :off)
    result = build_order(status)
    Process.put(:lab_notifications, :sync)
    result
  end

  defp build_order(status) do
    customer = create_customer(%{name: "Valentina Ríos", email: "val@test.local"})

    {:ok, o} =
      Lab.create_order(staff(), %{"customer_id" => customer.id}, [
        %{"format" => "35mm", "service_id" => service("Revelado").id}
      ])

    m = miguel()

    Enum.reduce(path_to(status), o, fn to, acc ->
      {:ok, acc} = Lab.transition(acc, to, m)
      acc
    end)
  end

  defp path_to("recibido"), do: []
  defp path_to("en_proceso"), do: ~w(recogido en_proceso)

  # Puts bytes in storage the way the browser would, then registers them.
  defp upload(order, user, filename, bytes \\ "jpegbytes") do
    {:ok, slot} = Galleries.upload_slot(order, kind(filename), user)
    Local.put(slot.key, bytes)

    Galleries.register_file(order, user, %{
      key: slot.key,
      thumb_key: slot.thumb_key,
      filename: filename
    })
  end

  defp kind(name), do: elem(Galleries.kind_for(name), 1)

  describe "uploading" do
    test "records the real size reported by storage, with a random key" do
      o = order()
      assert {:ok, file} = upload(o, miguel(), "IMG 001.jpg", String.duplicate("x", 1234))
      assert file.byte_size == 1234
      assert file.kind == "photo"
      assert file.filename == "IMG 001.jpg"
      refute file.key =~ "IMG"
      assert file.key =~ ~r/^lab\/#{o.id}\/[A-Za-z0-9_-]+$/
    end

    test "refuses an object that was never uploaded" do
      o = order()
      key = Storage.new_key(o.id)

      assert {:error, :object_missing} =
               Galleries.register_file(o, miguel(), %{key: key, filename: "a.jpg"})
    end

    test "refuses keys that belong to another order and unsupported types" do
      o = order()
      other = order()
      {:ok, slot} = Galleries.upload_slot(other, "photo", miguel())
      Local.put(slot.key, "x")

      assert {:error, :invalid_key} =
               Galleries.register_file(o, miguel(), %{key: slot.key, filename: "a.jpg"})

      assert {:error, :unsupported_type} =
               Galleries.register_file(o, miguel(), %{
                 key: Storage.new_key(o.id),
                 filename: "a.exe"
               })
    end

    test "only the lab owner or an admin may upload, delete or publish" do
      o = order()
      emp = staff()
      assert {:error, :forbidden} = Galleries.upload_slot(o, "photo", emp)
      assert {:error, :forbidden} = Galleries.publish(o.id, emp)
      {:ok, file} = upload(o, miguel(), "a.jpg")
      assert {:error, :forbidden} = Galleries.delete_file(emp, file.id)

      admin = create_user(%{role: "admin", stations: []})
      assert {:ok, _} = Galleries.upload_slot(o, "photo", admin)
    end

    test "deleting a file removes it from storage too" do
      o = order()
      m = miguel()
      {:ok, file} = upload(o, m, "a.jpg")
      assert {:ok, _} = Storage.head(file.key)
      assert :ok = Galleries.delete_file(m, file.id)
      assert :not_found = Storage.head(file.key)
      assert is_nil(CRC.Repo.get(StoredFile, file.id))
    end
  end

  describe "publishing" do
    test "needs files and an order that is already in the lab" do
      m = miguel()
      early = order("recibido")
      {:ok, _} = upload(early, m, "a.jpg")
      assert {:error, :order_not_ready} = Galleries.publish(early.id, m)

      empty = order()
      assert {:error, :no_files} = Galleries.publish(empty.id, m)
    end

    test "sets a 15-day window, moves en_proceso to listo and emails the customer" do
      o = order()
      m = miguel()
      {:ok, _} = upload(o, m, "a.jpg")
      now = ~U[2026-12-10 18:00:00Z]

      assert {:ok, g} = Galleries.publish(o.id, m, now)
      assert g.published_at == now
      assert g.expires_at == ~U[2026-12-25 18:00:00Z]
      assert Lab.get_order!(o.id).status == "listo"

      assert_email_sent(fn email ->
        assert email.subject =~ "Tus fotos están listas"
        assert email.text_body =~ "/rollo/#{o.tracking_token}"
        assert email.text_body =~ "25 de diciembre"
      end)
    end

    test "cannot be published twice" do
      o = order()
      m = miguel()
      {:ok, _} = upload(o, m, "a.jpg")
      {:ok, _} = Galleries.publish(o.id, m)
      assert {:error, :already_published} = Galleries.publish(o.id, m)
    end
  end

  describe "customer view" do
    setup do
      o = order()
      m = miguel()
      {:ok, _} = upload(o, m, "a.jpg")
      {:ok, _} = upload(o, m, "todo.zip", "zipbytes")
      %{o: o, m: m}
    end

    test "nothing until published", %{o: o} do
      assert :none = Galleries.public_view(o.id)
    end

    test "is visible while the window is open and never exposes storage keys", %{o: o, m: m} do
      now = ~U[2026-12-10 18:00:00Z]
      {:ok, _} = Galleries.publish(o.id, m, now)

      assert {:ok, view} = Galleries.public_view(o.id, DateTime.add(now, 14 * 86_400))
      assert [%{filename: "a.jpg"}] = view.photos
      assert [%{filename: "todo.zip", byte_size: 8}] = view.archives
      refute inspect(view.photos) =~ "lab/#{o.id}/"
    end

    test "expiry is enforced at read time, even if the janitor never ran", %{o: o, m: m} do
      now = ~U[2026-12-10 18:00:00Z]
      {:ok, g} = Galleries.publish(o.id, m, now)

      assert {:expired, _} = Galleries.public_view(o.id, DateTime.add(g.expires_at, 1))
      assert {:expired, _} = Galleries.public_view(o.id, g.expires_at)
    end

    test "URLs never outlive the gallery and last at most an hour", %{o: o, m: m} do
      now = ~U[2026-12-10 18:00:00Z]
      {:ok, g} = Galleries.publish(o.id, m, now)

      assert Galleries.url_ttl(g, now) == 3600
      assert Galleries.url_ttl(g, DateTime.add(g.expires_at, -90)) == 90
    end
  end

  describe "maintenance" do
    setup do
      o = order()
      m = miguel()
      {:ok, f1} = upload(o, m, "a.jpg")
      {:ok, g} = Galleries.publish(o.id, m, ~U[2026-12-10 18:00:00Z])
      # drain the "ready" email so reminder assertions are unambiguous
      assert_email_sent(subject: "Tus fotos están listas · bolsa #{o.code}")
      %{o: o, f1: f1, g: g}
    end

    test "reminds once, three days before expiry", %{g: g} do
      assert %{reminded: 0} = Galleries.run_maintenance(DateTime.add(g.expires_at, -4 * 86_400))

      inside = DateTime.add(g.expires_at, -2 * 86_400)
      assert %{reminded: 1} = Galleries.run_maintenance(inside)
      assert_email_sent(fn email -> assert email.subject =~ "se borran pronto" end)

      assert %{reminded: 0} = Galleries.run_maintenance(inside)
      refute_email_sent()
    end

    test "purges expired files from storage and marks the gallery purged", %{f1: f1, g: g, o: o} do
      assert %{purged: 0} = Galleries.run_maintenance(DateTime.add(g.expires_at, -1))
      assert {:ok, _} = Storage.head(f1.key)

      after_expiry = DateTime.add(g.expires_at, 1)
      assert %{purged: 1} = Galleries.run_maintenance(after_expiry)
      assert :not_found = Storage.head(f1.key)
      assert CRC.Repo.get!(Gallery, g.id).purged_at
      assert {:expired, _} = Galleries.public_view(o.id, after_expiry)
      assert %{purged: 0} = Galleries.run_maintenance(DateTime.add(g.expires_at, 2))
    end

    test "treats objects that are already gone as deleted", %{f1: f1, g: g} do
      File.rm!(Local.path(f1.key))
      assert %{purged: 1} = Galleries.run_maintenance(DateTime.add(g.expires_at, 1))
    end

    test "unpublished drafts are cleaned after 30 days" do
      o = order()
      {:ok, f} = upload(o, miguel(), "draft.jpg")
      draft = Galleries.get_by_order(o.id)
      created = DateTime.from_naive!(draft.inserted_at |> DateTime.to_naive(), "Etc/UTC")

      # The published gallery from setup also expires in this window: look at the draft's own file.
      Galleries.run_maintenance(DateTime.add(created, 29 * 86_400))
      assert {:ok, _} = Storage.head(f.key)
      Galleries.run_maintenance(DateTime.add(created, 31 * 86_400))
      assert :not_found = Storage.head(f.key)
    end
  end

  describe "unconfigured storage" do
    test "every call returns :not_configured instead of crashing" do
      original = Application.get_env(:crc, :lab_storage)
      Application.delete_env(:crc, :lab_storage)
      on_exit(fn -> Application.put_env(:crc, :lab_storage, original) end)

      refute Storage.configured?()
      assert {:error, :not_configured} = Storage.presign_put("lab/1/x")
      assert {:error, :not_configured} = Storage.head("lab/1/x")
    end
  end
end
