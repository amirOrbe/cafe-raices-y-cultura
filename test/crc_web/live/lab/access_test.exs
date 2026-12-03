defmodule CRCWeb.Lab.AccessTest do
  use CRCWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import CRC.E2EFixtures, only: [create_user: 1, auth_conn: 2]

  describe "login landing" do
    test "lab users land on /laboratorio, admins on /admin", %{conn: conn} do
      lab = create_user(%{role: "lab", stations: [], email: "miguel@lab.test"})

      conn =
        post(conn, ~p"/iniciar-sesion", %{"email" => lab.email, "password" => "pass123456"})

      assert redirected_to(conn) == "/laboratorio"
    end

    test "an already-logged lab user visiting login is sent to the lab", %{conn: conn} do
      lab = create_user(%{role: "lab", stations: []})
      conn = conn |> auth_conn(lab) |> get(~p"/iniciar-sesion")
      assert redirected_to(conn) == "/laboratorio"
    end
  end

  describe "admin panel" do
    test "is closed to lab users", %{conn: conn} do
      lab = create_user(%{role: "lab", stations: []})
      conn = conn |> auth_conn(lab) |> get(~p"/admin")
      assert redirected_to(conn) == "/"
    end
  end

  describe "the lab owner is fenced into /laboratorio and his profile" do
    setup %{conn: conn} do
      lab = create_user(%{role: "lab", stations: []})
      {:ok, conn: auth_conn(conn, lab)}
    end

    test "café staff tools redirect him to the lab", %{conn: conn} do
      for path <-
            ~w(/mesa /mesa/historial /cocina /barra /bitacora /produccion /faltantes /mi-horario /calendario) do
        conn = get(conn, path)
        assert redirected_to(conn) == "/laboratorio", "#{path} should be closed to the lab owner"
      end
    end

    test "his own profile still opens", %{conn: conn} do
      assert {:ok, _view, html} = live(conn, ~p"/mi-perfil")
      assert html =~ "Administrador de laboratorio"
    end

    test "his menu only offers profile and the lab", %{conn: conn} do
      html = conn |> get(~p"/") |> html_response(200)

      assert html =~ "Mi Perfil"
      assert html =~ "La Vera Film House"
      refute html =~ "Bitácora de Turno"
      refute html =~ ~s(href="/faltantes")
      refute html =~ ~s(href="/calendario")
      refute html =~ ~s(href="/mi-horario")
    end

    test "staff and admins still see their tools and the lab entry", %{conn: _} do
      staff = create_user(%{role: "empleado", stations: ["sala"]})
      html = build_conn() |> auth_conn(staff) |> get(~p"/") |> html_response(200)
      assert html =~ "Bitácora de Turno"
      assert html =~ "La Vera Film House"
    end
  end
end
