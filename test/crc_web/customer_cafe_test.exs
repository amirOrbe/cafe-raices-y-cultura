defmodule CRCWeb.CustomerCafeTest do
  @moduledoc "What a customer sees of their own café history on /mi-cuenta: stamps and closed bills."
  use CRCWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  import CRC.E2EFixtures,
    only: [
      create_user: 1,
      create_waiter: 0,
      create_category: 0,
      create_food_item: 2,
      create_order: 1,
      add_item: 2,
      associate_customer: 2,
      close_order_for: 2,
      create_reward_tier: 1,
      auth_conn: 2
    ]

  alias CRC.{Accounts, CRM, Orders}

  defp customer_user do
    user =
      create_user(%{
        role: "cliente",
        stations: [],
        phone: "5512345678",
        email: "c#{System.unique_integer([:positive])}@test.com"
      })

    {:ok, user} = Accounts.confirm_user_email(user)
    {:ok, customer} = CRM.customer_for_user(user)
    {user, customer}
  end

  # A closed café bill for the customer (records the loyalty visit, like the counter does).
  defp closed_bill(customer) do
    waiter = create_waiter()
    item = create_food_item(create_category().id, "Chilaquiles")

    order = create_order(%{user_id: waiter.id})
    add_item(order.id, item.id)
    order |> associate_customer(customer) |> close_order_for(waiter)
  end

  test "shows stamps progress toward the next reward", %{conn: conn} do
    create_reward_tier(%{visits_required: 6, benefit: "Café gratis"})
    {user, customer} = customer_user()
    closed_bill(customer)

    {:ok, _view, html} = live(auth_conn(conn, user), ~p"/mi-cuenta")

    assert html =~ "Tus sellos"
    assert html =~ ~r/>1<\/span>\s*visita registrada/
    assert html =~ "Te faltan 5 visitas"
    assert html =~ "Café gratis"
  end

  test "an earned reward is listed as available", %{conn: conn} do
    create_reward_tier(%{visits_required: 1, benefit: "Postre gratis"})
    {user, customer} = customer_user()
    closed_bill(customer)

    {:ok, _view, html} = live(auth_conn(conn, user), ~p"/mi-cuenta")
    assert html =~ "Postre gratis"
    assert html =~ "Disponible"
  end

  test "lists closed bills and opens the ticket page", %{conn: conn} do
    {user, customer} = customer_user()
    bill = closed_bill(customer)

    {:ok, view, html} = live(auth_conn(conn, user), ~p"/mi-cuenta")
    assert html =~ "Tus cuentas del café"
    assert html =~ "ticket-#{bill.id}"
    assert html =~ "Efectivo"

    assert {:error, {:redirect, %{to: "/cuenta/" <> token}}} =
             render_click(view, "open_ticket", %{"id" => to_string(bill.id)})

    assert Orders.get_order_by_token!(token).id == bill.id
  end

  test "open bills are not listed", %{conn: conn} do
    {user, customer} = customer_user()
    open = create_order(%{}) |> associate_customer(customer)

    {:ok, _view, html} = live(auth_conn(conn, user), ~p"/mi-cuenta")
    refute html =~ "ticket-#{open.id}"
    refute html =~ "Tus cuentas del café"
  end

  test "never shows or opens another customer's bills", %{conn: conn} do
    {mine, _} = customer_user()
    {_other, other_customer} = customer_user()
    theirs = closed_bill(other_customer)

    {:ok, view, html} = live(auth_conn(conn, mine), ~p"/mi-cuenta")
    refute html =~ "ticket-#{theirs.id}"

    html = render_click(view, "open_ticket", %{"id" => to_string(theirs.id)})
    assert html =~ "No encontramos ese ticket"
    # No bill link was created for a bill that is not theirs.
    assert is_nil(Orders.get_order!(theirs.id).bill_token)
  end

  test "a made-up ticket id is handled", %{conn: conn} do
    {user, _} = customer_user()
    {:ok, view, _} = live(auth_conn(conn, user), ~p"/mi-cuenta")

    assert render_click(view, "open_ticket", %{"id" => "abc"}) =~ "No encontramos ese ticket"
    assert render_click(view, "open_ticket", %{"id" => "999999"}) =~ "No encontramos ese ticket"
  end

  test "an unconfirmed account sees no café history", %{conn: conn} do
    user = create_user(%{role: "cliente", stations: [], phone: "5512345678"})
    {:ok, _view, html} = live(auth_conn(conn, user), ~p"/mi-cuenta")

    refute html =~ "Tus sellos"
    refute html =~ "Tus cuentas del café"
  end

  test "an account adopting an existing counter customer sees that history", %{conn: conn} do
    user =
      create_user(%{
        role: "cliente",
        stations: [],
        phone: "5512345678",
        email: "vieja@test.com"
      })

    {:ok, existing} =
      CRM.create_customer(%{name: "Vieja Clienta", phone: "5598765432", email: "vieja@test.com"})

    bill = closed_bill(existing)

    {:ok, user} = Accounts.confirm_user_email(user)
    {:ok, _view, html} = live(auth_conn(conn, user), ~p"/mi-cuenta")
    assert html =~ "ticket-#{bill.id}"
  end
end
