defmodule CRCWeb.Lab.LabLiveTest do
  use CRCWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import CRC.E2EFixtures, only: [create_user: 1, create_customer: 1, auth_conn: 2]

  alias CRC.Lab

  defp staff, do: create_user(%{role: "empleado", stations: ["sala"]})
  defp miguel, do: create_user(%{role: "lab", stations: []})

  defp order_for(user, customer_overrides \\ %{}) do
    customer =
      create_customer(Map.merge(%{name: "Ana Rollos", email: "ana@test.com"}, customer_overrides))

    service = Enum.find(Lab.list_services(), &(&1.name == "Revelado"))

    {:ok, order} =
      Lab.create_order(user, %{"customer_id" => customer.id}, [
        %{"format" => "35mm", "service_id" => service.id}
      ])

    order
  end

  describe "access" do
    test "anonymous visitors are sent to login", %{conn: conn} do
      conn = get(conn, ~p"/laboratorio")
      assert redirected_to(conn) == "/iniciar-sesion"
    end

    test "customers (role cliente) cannot enter", %{conn: conn} do
      client = create_user(%{role: "cliente", stations: []})
      conn = conn |> auth_conn(client) |> get(~p"/laboratorio")
      assert redirected_to(conn) == "/"
    end

    test "deactivated lab user cannot enter", %{conn: conn} do
      off = create_user(%{role: "lab", stations: [], is_active: false})
      conn = conn |> auth_conn(off) |> get(~p"/laboratorio")
      assert redirected_to(conn) == "/"
    end

    test "staff and the lab owner can", %{conn: conn} do
      for user <- [staff(), miguel()] do
        assert {:ok, _view, html} = conn |> auth_conn(user) |> live(~p"/laboratorio")
        assert html =~ "Rollos en el laboratorio"
      end
    end

    test "staff cannot open the price catalog but the lab owner can", %{conn: conn} do
      assert {:error, {:live_redirect, %{to: "/laboratorio"}}} =
               conn |> auth_conn(staff()) |> live(~p"/laboratorio/servicios")

      assert {:ok, _view, html} = conn |> auth_conn(miguel()) |> live(~p"/laboratorio/servicios")
      assert html =~ "Servicios y precios"
    end
  end

  describe "board" do
    test "lists orders and the lab owner advances one with one tap", %{conn: conn} do
      order = order_for(staff())
      {:ok, view, html} = conn |> auth_conn(miguel()) |> live(~p"/laboratorio")

      assert html =~ order.code
      assert html =~ "Ana Rollos"

      view |> element("#order-#{order.id} button", "Marcar recogido") |> render_click()
      assert Lab.get_order!(order.id).status == "recogido"
    end

    test "staff see no lab step on a fresh bag, and can search by code", %{conn: conn} do
      order = order_for(staff())
      other = order_for(staff(), %{name: "Beto Otro"})
      {:ok, view, html} = conn |> auth_conn(staff()) |> live(~p"/laboratorio")

      refute html =~ "Marcar recogido"

      html = view |> form("form[phx-change=search]", %{query: order.code}) |> render_change()
      assert html =~ order.code
      refute html =~ other.code
    end
  end

  describe "detail" do
    test "staff deliver a returned bag, which needs a payment method", %{conn: conn} do
      order = order_for(staff())
      m = miguel()
      {:ok, o} = Lab.transition(order, "recogido", m)
      {:ok, o} = Lab.transition(o, "en_proceso", m)
      {:ok, o} = Lab.transition(o, "devuelto", m)

      {:ok, view, html} = conn |> auth_conn(staff()) |> live(~p"/laboratorio/#{o.id}")
      assert html =~ "Entregar y marcar pagado"

      html = view |> form("form[phx-submit=deliver]", %{}) |> render_submit()
      assert html =~ "Elige cómo pagó"
      assert Lab.get_order!(o.id).status == "devuelto"

      view |> form("form[phx-submit=deliver]", %{payment_method: "tarjeta"}) |> render_submit()
      done = Lab.get_order!(o.id)
      assert done.status == "entregado"
      assert done.payment_method == "tarjeta"
    end

    test "unknown ids bounce back to the board", %{conn: conn} do
      assert {:error, {:live_redirect, %{to: "/laboratorio"}}} =
               conn |> auth_conn(staff()) |> live(~p"/laboratorio/999999")
    end
  end

  describe "new order" do
    test "registers rolls for a customer and lands on the new bag", %{conn: conn} do
      customer = create_customer(%{name: "Cliente Nuevo", email: "c@test.com"})
      service = Enum.find(Lab.list_services(), &(&1.name == "Revelado"))
      {:ok, view, _} = conn |> auth_conn(staff()) |> live(~p"/laboratorio/nuevo")

      send(view.pid, {:customer_selected, customer})

      view
      |> form("#lab-order-form", %{
        "origin" => "mostrador",
        "rolls" => %{"0" => %{"format" => "120", "service_id" => service.id}}
      })
      |> render_submit()

      {path, _flash} = assert_redirect(view)
      assert "/laboratorio/" <> id = path
      order = Lab.get_order!(id)
      assert order.status == "recibido"
      assert order.customer_id == customer.id
      assert [%{format: "120"}] = order.rolls
    end

    test "asks for the email when the customer has none", %{conn: conn} do
      customer = create_customer(%{name: "Sin Correo", email: nil})
      service = Enum.find(Lab.list_services(), &(&1.name == "Revelado"))
      {:ok, view, _} = conn |> auth_conn(staff()) |> live(~p"/laboratorio/nuevo")
      send(view.pid, {:customer_selected, customer})

      params = %{"rolls" => %{"0" => %{"format" => "35mm", "service_id" => service.id}}}
      html = view |> form("#lab-order-form", params) |> render_submit()
      assert html =~ "Pide el correo del cliente"

      view
      |> form("#lab-order-form", Map.put(params, "email", "nuevo@test.com"))
      |> render_submit()

      {path, _} = assert_redirect(view)
      assert "/laboratorio/" <> _ = path
      assert CRC.CRM.get_customer!(customer.id).email == "nuevo@test.com"
    end

    test "requires choosing a customer first", %{conn: conn} do
      {:ok, view, _} = conn |> auth_conn(staff()) |> live(~p"/laboratorio/nuevo")
      html = view |> form("#lab-order-form", %{}) |> render_submit()
      assert html =~ "Elige o registra al cliente"
    end
  end

  describe "public tracking page" do
    test "works with the token, without login, and reflects status changes", %{conn: conn} do
      order = order_for(staff())
      {:ok, view, html} = live(conn, ~p"/rollo/#{order.tracking_token}")
      assert html =~ "Tus rollos están en buenas manos"
      assert html =~ order.code
      refute html =~ "$"

      {:ok, _} = Lab.transition(order, "recogido", miguel())
      assert render(view) =~ "ya van camino al laboratorio"
    end

    test "the short code does not open it", %{conn: conn} do
      order = order_for(staff())
      assert {:error, {:redirect, %{to: "/"}}} = live(conn, ~p"/rollo/#{order.code}")
    end

    test "shows the amount to pay at the café once the bag is back", %{conn: conn} do
      order = order_for(staff())
      m = miguel()
      {:ok, o} = Lab.transition(order, "recogido", m)
      {:ok, o} = Lab.transition(o, "en_proceso", m)
      {:ok, o} = Lab.transition(o, "devuelto", m)

      {:ok, _view, html} = live(conn, ~p"/rollo/#{o.tracking_token}")
      assert html =~ "te esperan en CRC"
      assert html =~ "$100"
    end
  end
end
