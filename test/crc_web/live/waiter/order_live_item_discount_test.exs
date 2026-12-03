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

  test "waiter applies it from the comanda", %{conn: conn, order: order, pan_line: line} do
    {:ok, lv, _} = live(conn, "/mesa/#{order.id}")

    lv
    |> element("button[phx-value-id='#{line.id}'][phx-click='toggle_item_discount']")
    |> render_click()

    html = lv |> form("form[phx-submit='set_item_discount']", %{"pct" => "30"}) |> render_submit()
    assert html =~ "-30%"

    assert Orders.get_order!(order.id).order_items
           |> Enum.find(&(&1.id == line.id))
           |> Map.get(:discount_percentage) == 30
  end

  test "waiter can remove a discount by setting it to 0", %{
    conn: conn,
    order: order,
    pan_line: line
  } do
    original = Orders.calculate_order_total(Orders.get_order!(order.id))
    {:ok, lv, _} = live(conn, "/mesa/#{order.id}")

    for pct <- ["30", "0"] do
      lv
      |> element("button[phx-value-id='#{line.id}'][phx-click='toggle_item_discount']")
      |> render_click()

      lv |> form("form[phx-submit='set_item_discount']", %{"pct" => pct}) |> render_submit()
    end

    reloaded = Orders.get_order!(order.id)
    assert Enum.find(reloaded.order_items, &(&1.id == line.id)).discount_percentage == 0
    assert Decimal.equal?(Orders.calculate_order_total(reloaded), original)
    refute render(lv) =~ "-30%"
  end
end
