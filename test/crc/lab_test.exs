defmodule CRC.LabTest do
  use CRC.DataCase, async: true

  import CRC.E2EFixtures, only: [create_user: 1, create_customer: 0]

  alias CRC.Lab

  defp staff, do: create_user(%{role: "empleado", stations: ["sala"]})
  defp miguel, do: create_user(%{role: "lab", stations: []})
  defp admin, do: create_user(%{role: "admin", stations: []})

  defp service(name) do
    Enum.find(Lab.list_services(), &(&1.name =~ name))
  end

  defp roll(service_name, extras \\ [], extra \\ %{}) do
    Map.merge(
      %{
        "format" => "35mm",
        "service_id" => service(service_name).id,
        "extra_ids" => Enum.map(extras, &service(&1).id)
      },
      extra
    )
  end

  defp new_order(user \\ nil, attrs \\ %{}, rolls \\ nil) do
    user = user || staff()
    customer = create_customer()

    {:ok, order} =
      Lab.create_order(
        user,
        Map.merge(%{"customer_id" => customer.id}, attrs),
        rolls || [roll("Revelado y digitalizado")]
      )

    {order, user}
  end

  describe "create_order/3" do
    test "counter orders start as recibido with a code, token, event and snapshot prices" do
      {order, user} =
        new_order(nil, %{}, [roll("Revelado y digitalizado", ["express", "remjet"])])

      assert order.status == "recibido"
      assert order.code =~ ~r/^LV-[2-9A-HJKMNP-Z]{4}$/
      assert byte_size(order.tracking_token) >= 30
      assert Decimal.equal?(order.total, 260)
      assert [%{service_price: price, line_total: line}] = order.rolls
      assert Decimal.equal?(price, 180)
      assert Decimal.equal?(line, 260)
      assert [%{from_status: nil, to_status: "recibido", user_id: uid}] = order.events
      assert uid == user.id
    end

    test "later catalog edits do not change an existing order" do
      {order, _} = new_order()
      svc = service("Revelado y digitalizado")
      {:ok, _} = Lab.update_service(svc, %{price: 999})

      assert Decimal.equal?(Lab.get_order!(order.id).total, 180)
    end

    test "home pickups start as recogido and need an address" do
      lab = miguel()
      customer = create_customer()

      assert {:error, cs} =
               Lab.create_order(lab, %{"customer_id" => customer.id, "origin" => "domicilio"}, [
                 roll("Revelado")
               ])

      assert %{pickup_address: [_]} = errors_on(cs)

      assert {:ok, order} =
               Lab.create_order(
                 lab,
                 %{
                   "customer_id" => customer.id,
                   "origin" => "domicilio",
                   "pickup_address" => "Calle 1"
                 },
                 [roll("Revelado")]
               )

      assert order.status == "recogido"
    end

    test "quote-only printing needs a custom price" do
      assert {:error, cs} = create_with(roll("Impresión"))
      assert %{rolls: [_]} = errors_on(cs)

      assert {:ok, order} = create_with(roll("Impresión", [], %{"custom_price" => "450"}))
      assert Decimal.equal?(order.total, 450)
    end

    test "requires at least one roll and a valid service" do
      customer = create_customer()
      assert {:error, cs} = Lab.create_order(staff(), %{"customer_id" => customer.id}, [])
      assert %{rolls: [_]} = errors_on(cs)

      bad = %{"service_id" => service("express").id}
      assert {:error, _} = Lab.create_order(staff(), %{"customer_id" => customer.id}, [bad])
    end

    test "clients cannot create orders" do
      client = create_user(%{role: "cliente", stations: []})
      customer = create_customer()

      assert {:error, :forbidden} =
               Lab.create_order(client, %{"customer_id" => customer.id}, [roll("Revelado")])
    end

    test "codes are unique across orders" do
      codes = for _ <- 1..30, do: elem(new_order(), 0).code
      assert length(Enum.uniq(codes)) == 30
    end

    defp create_with(roll_params) do
      customer = create_customer()
      Lab.create_order(staff(), %{"customer_id" => customer.id}, [roll_params])
    end
  end

  describe "transition/4" do
    test "the happy path moves through every status and logs each event" do
      {order, staff} = new_order()
      lab = miguel()

      assert {:ok, o} = Lab.transition(order, "recogido", lab)
      assert {:ok, o} = Lab.transition(o, "en_proceso", lab)
      assert {:ok, o} = Lab.transition(o, "devuelto", lab)

      assert {:ok, o} =
               Lab.transition(o, "entregado", staff, payment: %{"payment_method" => "efectivo"})

      assert o.status == "entregado"
      assert o.payment_status == "pagado"
      assert o.payment_method == "efectivo"
      assert o.paid_at

      assert Enum.map(o.events, & &1.to_status) ==
               ~w(recibido recogido en_proceso devuelto entregado)
    end

    test "rejects statuses that are not next in the graph" do
      {order, _} = new_order()
      assert {:error, :invalid_transition} = Lab.transition(order, "entregado", admin())
      assert {:error, :invalid_transition} = Lab.transition(order, "en_proceso", miguel())
      assert Lab.get_order!(order.id).status == "recibido"
    end

    test "staff cannot do the lab's steps and the lab cannot deliver" do
      {order, staff} = new_order()
      assert {:error, :invalid_transition} = Lab.transition(order, "recogido", staff)

      {:ok, o} = Lab.transition(order, "recogido", miguel())
      {:ok, o} = Lab.transition(o, "en_proceso", miguel())
      {:ok, o} = Lab.transition(o, "devuelto", miguel())
      assert {:error, :invalid_transition} = Lab.transition(o, "entregado", miguel())
    end

    test "delivery requires a payment method and stays pending without it" do
      {order, staff} = new_order()
      admin = admin()
      {:ok, o} = Lab.transition(order, "recogido", admin)
      {:ok, o} = Lab.transition(o, "en_proceso", admin)
      {:ok, o} = Lab.transition(o, "devuelto", admin)

      assert {:error, %Ecto.Changeset{} = cs} = Lab.transition(o, "entregado", staff)
      assert %{payment_method: [_]} = errors_on(cs)
      assert Lab.get_order!(o.id).status == "devuelto"
    end

    test "staff may cancel only before pickup" do
      {order, staff} = new_order()
      {:ok, o} = Lab.transition(order, "recogido", miguel())
      assert {:error, :invalid_transition} = Lab.transition(o, "cancelado", staff)

      {order2, staff2} = new_order()
      assert {:ok, %{status: "cancelado"}} = Lab.transition(order2, "cancelado", staff2)
    end

    test "a stale order struct cannot jump a step another user already took" do
      {order, _} = new_order()
      lab = miguel()
      {:ok, _} = Lab.transition(order, "recogido", lab)
      assert {:error, :invalid_transition} = Lab.transition(order, "recogido", lab)
    end

    test "inactive users get nothing" do
      {order, _} = new_order()
      off = create_user(%{role: "lab", stations: [], is_active: false})
      assert Lab.available_transitions(order, off) == []
    end
  end

  describe "lookup" do
    test "finds by code (with or without prefix, any case) and by token" do
      {order, _} = new_order()
      short = String.replace_prefix(order.code, "LV-", "")

      assert Lab.get_order_by_code(String.downcase(order.code)).id == order.id
      assert Lab.get_order_by_code(" " <> short <> " ").id == order.id
      assert Lab.get_order_by_token!(order.tracking_token).id == order.id
      assert_raise Ecto.NoResultsError, fn -> Lab.get_order_by_token!("nope") end
    end

    test "list_orders filters by status and searches by code or customer" do
      {order, _} = new_order()
      {other, _} = new_order()
      {:ok, _} = Lab.transition(other, "cancelado", admin())

      ids = Lab.list_orders(statuses: Lab.active_statuses()) |> Enum.map(& &1.id)
      assert order.id in ids
      refute other.id in ids

      assert [%{id: id}] = Lab.list_orders(query: order.code)
      assert id == order.id
    end
  end
end
