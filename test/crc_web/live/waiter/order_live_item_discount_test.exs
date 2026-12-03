defmodule CRCWeb.Waiter.OrderLiveItemDiscountTest do
  use CRCWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import CRC.E2EFixtures

  alias CRC.Orders

  setup %{conn: conn} do
    user = create_waiter()
    conn = init_test_session(conn, %{"user_id" => user.id})
    cat = create_category()
    pan = create_food_item(cat.id, "Pan del jueves")
    cafe = create_food_item(cat.id, "Plato normal")
    order = create_order(%{customer_name: "Mesa 1", user_id: user.id})
    pan_line = add_item(order.id, pan.id, 2)
    _other = add_item(order.id, cafe.id, 1)
    %{conn: conn, order: order, pan_line: pan_line, pan: pan, cafe: cafe}
  end

  test "discount applies only to the chosen line", %{
    order: order,
    pan_line: line,
    pan: pan,
    cafe: cafe
  } do
    before = Orders.calculate_order_total(Orders.get_order!(order.id))
    assert {:ok, _} = Orders.set_item_discount(line.id, 50)
    after_total = Orders.calculate_order_total(Orders.get_order!(order.id))

    expected_drop = Decimal.mult(pan.price, Decimal.new(2)) |> Decimal.div(Decimal.new(2))
    assert Decimal.equal?(Decimal.sub(before, after_total), expected_drop)

    assert Decimal.equal?(
             Decimal.add(after_total, expected_drop),
             Decimal.add(Decimal.mult(pan.price, 2), cafe.price)
           )
  end

  test "rejects out-of-range values and closed orders", %{order: order, pan_line: line} do
    assert {:error, %Ecto.Changeset{}} = Orders.set_item_discount(line.id, 150)
    {:ok, _} = Orders.close_order(Orders.get_order!(order.id), %{payment_method: "tarjeta"})
    assert {:error, :order_closed} = Orders.set_item_discount(line.id, 10)
  end

  defp open_discount(lv, line) do
    unless has_element?(lv, "button[phx-value-id='#{line.id}'][phx-click='toggle_item_discount']") do
      lv
      |> element("button[phx-value-id='#{line.id}'][phx-click='toggle_item_more']")
      |> render_click()
    end

    lv
    |> element("button[phx-value-id='#{line.id}'][phx-click='toggle_item_discount']")
    |> render_click()
  end

  defp discount_of(order, line) do
    Orders.get_order!(order.id).order_items
    |> Enum.find(&(&1.id == line.id))
    |> Map.get(:discount_percentage)
  end

  test "waiter applies a custom percentage from \"Más\"", %{
    conn: conn,
    order: order,
    pan_line: line
  } do
    {:ok, lv, _} = live(conn, "/mesa/#{order.id}")
    open_discount(lv, line)

    html = lv |> form("form[phx-submit='set_item_discount']", %{"pct" => "30"}) |> render_submit()
    assert html =~ "-30%"
    assert discount_of(order, line) == 30
  end

  test "waiter applies a preset in one tap", %{conn: conn, order: order, pan_line: line} do
    {:ok, lv, _} = live(conn, "/mesa/#{order.id}")
    open_discount(lv, line)

    lv |> element("button[phx-click='set_item_discount'][phx-value-pct='20']") |> render_click()
    assert discount_of(order, line) == 20
  end

  test "waiter can remove a discount with \"Quitar descuento\"", %{
    conn: conn,
    order: order,
    pan_line: line
  } do
    original = Orders.calculate_order_total(Orders.get_order!(order.id))
    {:ok, lv, _} = live(conn, "/mesa/#{order.id}")

    open_discount(lv, line)
    lv |> element("button[phx-click='set_item_discount'][phx-value-pct='50']") |> render_click()
    assert discount_of(order, line) == 50

    open_discount(lv, line)
    lv |> element("button", "Quitar descuento") |> render_click()

    reloaded = Orders.get_order!(order.id)
    assert discount_of(order, line) == 0
    assert Decimal.equal?(Orders.calculate_order_total(reloaded), original)
    refute render(lv) =~ "-50%"
  end

  test "a line with a note and an exclusion shows a summary while \"Más\" is closed", %{
    conn: conn,
    order: order,
    pan_line: line
  } do
    {:ok, _} = Orders.update_item(line, %{notes: "sin azúcar", for_person: "señora"})
    {:ok, lv, _} = live(conn, "/mesa/#{order.id}")

    assert has_element?(lv, "p", "Nota: sin azúcar")
    assert has_element?(lv, "p", "Para señora")
  end

  test "the payment step says how much came off in dish discounts", %{
    conn: conn,
    order: order,
    pan_line: line
  } do
    {:ok, _} = Orders.set_item_discount(line.id, 50)
    {:ok, lv, _} = live(conn, "/mesa/#{order.id}")

    html = render_click(lv, "show_payment_step")
    assert html =~ "Incluye $80 de descuento en platillos"
    assert html =~ "Elige el método de pago"
  end

  test "menu and comanda stay on screen together (no tabs to switch)", %{conn: conn, order: order} do
    {:ok, lv, html} = live(conn, "/mesa/#{order.id}")

    refute html =~ ~s(role="tablist")
    assert has_element?(lv, "input[name='query']")
    assert has_element?(lv, "button", "Enviar a cocina")
  end
end
