defmodule CRCWeb.StaffAccessTest do
  @moduledoc """
  Staff screens are for active admins and employees only. Customers (role "cliente"),
  the lab owner and deactivated staff must be turned away at both layers: the plug
  (plain request) and the LiveView on_mount (live navigation).
  """
  use CRCWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import CRC.E2EFixtures, only: [create_user: 1, auth_conn: 2]

  @staff_paths ~w(/bitacora /produccion /faltantes /mi-horario /calendario /mesa /mesa/historial /cocina /barra)

  defp user(role, extra \\ %{}), do: create_user(Map.merge(%{role: role, stations: []}, extra))

  for {label, role, extra} <- [
        {"a customer", "cliente", %{}},
        {"the lab owner", "lab", %{}}
      ],
      path <- @staff_paths do
    @path path
    @role role
    @extra Macro.escape(extra)

    test "#{label} is turned away from #{path} (plain request)", %{conn: conn} do
      conn = conn |> auth_conn(user(@role, unquote(@extra))) |> get(@path)
      assert redirected_to(conn) in ["/", "/laboratorio", "/mi-cuenta"]
    end

    test "#{label} is turned away from #{path} (live navigation)", %{conn: conn} do
      conn = auth_conn(conn, user(@role, unquote(@extra)))
      assert {:error, {kind, %{to: to}}} = live(conn, @path)
      assert kind in [:redirect, :live_redirect]
      assert to in ["/", "/laboratorio", "/mi-cuenta"]
    end
  end

  test "a deactivated employee with a live session is turned away", %{conn: conn} do
    conn = auth_conn(conn, user("empleado", %{stations: ["sala"], is_active: false}))
    assert {:error, {_, %{to: "/"}}} = live(conn, "/bitacora")
    assert conn |> get("/mesa") |> redirected_to() == "/"
  end

  test "a deactivated admin cannot use the admin panel", %{conn: conn} do
    conn = auth_conn(conn, user("admin", %{is_active: false}))
    assert conn |> get("/admin") |> redirected_to() == "/"
  end

  test "a customer cannot open the staff profile page", %{conn: conn} do
    conn = auth_conn(conn, user("cliente"))
    assert redirected_to(get(conn, "/mi-perfil")) in ["/", "/mi-cuenta"]
    assert {:error, {_, %{to: to}}} = live(conn, "/mi-perfil")
    assert to in ["/", "/mi-cuenta"]
  end

  test "the lab owner still reaches his own profile", %{conn: conn} do
    assert {:ok, _view, _html} = live(auth_conn(conn, user("lab")), "/mi-perfil")
  end

  test "an employee still gets in", %{conn: conn} do
    conn = auth_conn(conn, user("empleado", %{stations: ["sala"]}))
    assert {:ok, _view, _html} = live(conn, "/bitacora")
  end

  test "an admin still gets in", %{conn: conn} do
    conn = auth_conn(conn, user("admin"))
    assert {:ok, _view, _html} = live(conn, "/bitacora")
  end
end
