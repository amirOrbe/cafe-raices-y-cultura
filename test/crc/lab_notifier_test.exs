defmodule CRC.LabNotifierTest do
  use CRC.DataCase, async: true

  import Swoosh.TestAssertions
  import CRC.E2EFixtures, only: [create_user: 1, create_customer: 1]

  alias CRC.Lab
  alias CRC.Lab.Notifier

  defp staff, do: create_user(%{role: "empleado", stations: ["sala"]})
  defp miguel, do: create_user(%{role: "lab", stations: []})

  defp service(name), do: Enum.find(Lab.list_services(), &(&1.name =~ name))

  defp order(customer_attrs \\ %{}) do
    customer =
      create_customer(
        Map.merge(%{name: "Valentina Ríos", email: "val@test.local"}, customer_attrs)
      )

    {:ok, order} =
      Lab.create_order(staff(), %{"customer_id" => customer.id}, [
        %{"format" => "35mm", "service_id" => service("Revelado").id},
        %{"format" => "120", "service_id" => service("Revelado").id}
      ])

    order
  end

  defp last_event(order), do: order.events |> List.last()

  describe "deliver/2" do
    test "recibido: tells the customer with the bag code and a tracking link" do
      o = order()
      assert :ok = Notifier.deliver(o.id, last_event(o).id)

      assert_email_sent(fn email ->
        assert email.to == [{"Valentina Ríos", "val@test.local"}]
        assert email.subject =~ "Recibimos tus rollos"
        assert email.subject =~ o.code
        assert email.text_body =~ "/rollo/#{o.tracking_token}"
        assert email.html_body =~ "/rollo/#{o.tracking_token}"
        assert email.text_body =~ "2 rollos"
      end)
    end

    test "records emailed_at on the event" do
      o = order()
      event = last_event(o)
      assert is_nil(event.emailed_at)
      :ok = Notifier.deliver(o.id, event.id)
      assert CRC.Repo.get!(CRC.Lab.OrderEvent, event.id).emailed_at
    end

    test "does not send the same event twice" do
      o = order()
      :ok = Notifier.deliver(o.id, last_event(o).id)
      assert {:skipped, :already_sent} = Notifier.deliver(o.id, last_event(o).id)
    end

    test "each milestone has its own message; devuelto states the amount to pay" do
      o = order()
      m = miguel()
      {:ok, o} = Lab.transition(o, "recogido", m)
      :ok = Notifier.deliver(o.id, last_event(o).id)
      assert_email_sent(subject: "Miguel ya recogió tus rollos · bolsa #{o.code}")

      {:ok, o} = Lab.transition(o, "en_proceso", m)
      :ok = Notifier.deliver(o.id, last_event(o).id)
      assert_email_sent(subject: "Estamos revelando tus rollos · bolsa #{o.code}")

      {:ok, o} = Lab.transition(o, "devuelto", m)
      :ok = Notifier.deliver(o.id, last_event(o).id)

      assert_email_sent(fn email ->
        assert email.subject =~ "Tus rollos te esperan en CRC"
        assert email.text_body =~ "$200"
        assert email.text_body =~ "el pago se hace ahí"
      end)
    end

    test "quiet statuses (listo, entregado, cancelado) send nothing" do
      o = order()
      {:ok, o} = Lab.transition(o, "cancelado", staff())
      assert {:skipped, :quiet_status} = Notifier.deliver(o.id, last_event(o).id)
      assert_no_email_sent()
    end

    test "customers without an email are skipped, not an error" do
      o = order(%{email: nil})
      assert {:skipped, :no_email} = Notifier.deliver(o.id, last_event(o).id)
      assert_no_email_sent()
    end

    test "the customer's name cannot inject HTML into the email" do
      o = order(%{name: "<script>alert(1)</script> Eve"})
      :ok = Notifier.deliver(o.id, last_event(o).id)

      assert_email_sent(fn email ->
        refute email.html_body =~ "<script>"
        assert email.html_body =~ "&lt;script&gt;"
      end)
    end
  end

  describe "wiring into Lab" do
    test "creating an order and moving it emails the customer (sync mode)" do
      Process.put(:lab_notifications, :sync)
      o = order()
      assert_email_sent(subject: "Recibimos tus rollos · bolsa #{o.code}")

      {:ok, o} = Lab.transition(o, "recogido", miguel())
      assert_email_sent(subject: "Miguel ya recogió tus rollos · bolsa #{o.code}")
    end

    test "with notifications off nothing is sent" do
      Process.put(:lab_notifications, :off)
      _ = order()
      assert_no_email_sent()
    end
  end
end
