defmodule CRCWeb.Waiter.OrderLiveMobileViewTest do
  use CRCWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import CRC.E2EFixtures

  setup %{conn: conn} do
    user = create_waiter()
    conn = init_test_session(conn, %{"user_id" => user.id})
    cat = create_category()
    dish = create_food_item(cat.id, "Pan dulce")
    %{conn: conn, user: user, dish: dish}
  end

  # On phones the inactive panel carries the `hidden` utility (lg: always shows both).
  defp hidden?(lv, panel), do: has_element?(lv, "[data-panel='#{panel}'].hidden")

  test "an empty comanda opens on the menu, with no shortcut yet", %{conn: conn, user: user} do
    order = create_order(%{customer_name: "Mesa 1", user_id: user.id})
    {:ok, lv, _} = live(conn, "/mesa/#{order.id}")

    refute hidden?(lv, "menu")
    assert hidden?(lv, "comanda")
    refute has_element?(lv, "button", "Ver comanda")
  end

  test "a comanda with dishes opens on the comanda and counts them", %{
    conn: conn,
    user: user,
    dish: dish
  } do
    order = create_order(%{customer_name: "Mesa 2", user_id: user.id})
    add_item(order.id, dish.id, 3)
    {:ok, lv, _} = live(conn, "/mesa/#{order.id}")

    assert hidden?(lv, "menu")
    refute hidden?(lv, "comanda")
    assert has_element?(lv, "button[phx-value-view='comanda'] .badge", "3")
  end

  test "tabs switch views and the menu view offers a shortcut with the total", %{
    conn: conn,
    user: user,
    dish: dish
  } do
    order = create_order(%{customer_name: "Mesa 3", user_id: user.id})
    add_item(order.id, dish.id, 2)
    {:ok, lv, _} = live(conn, "/mesa/#{order.id}")

    lv |> element("button[role='tab'][phx-value-view='menu']") |> render_click()
    refute hidden?(lv, "menu")
    assert hidden?(lv, "comanda")
    assert has_element?(lv, "button", "Ver comanda · 2")
    assert has_element?(lv, "button", "$160")

    lv |> element("button", "Ver comanda") |> render_click()
    refute hidden?(lv, "comanda")
    refute has_element?(lv, "button", "Ver comanda")
  end
end
