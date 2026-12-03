defmodule CRCWeb.Admin.UsersLiveTest do
  use CRCWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  alias CRC.Accounts
  alias CRC.Accounts.User

  # ---------------------------------------------------------------------------
  # Helpers
  # ---------------------------------------------------------------------------

  defp insert_user(overrides \\ %{}) do
    attrs =
      Map.merge(
        %{
          name: "Usuario Test",
          email: "user_test#{System.unique_integer()}@cafe.com",
          role: "admin",
          password: "contraseña123"
        },
        overrides
      )

    {:ok, user} =
      %User{}
      |> User.changeset(attrs)
      |> CRC.Repo.insert()

    user
  end

  defp admin_session(conn) do
    admin = insert_user(%{name: "Admin Users", role: "admin"})
    {init_test_session(conn, %{"user_id" => admin.id}), admin}
  end

  defp cliente_session(conn) do
    cliente = insert_user(%{role: "cliente"})
    {init_test_session(conn, %{"user_id" => cliente.id}), cliente}
  end

  # ---------------------------------------------------------------------------
  # Tests
  # ---------------------------------------------------------------------------

  describe "access control" do
    test "redirects unauthenticated users to login", %{conn: conn} do
      assert {:error, {:redirect, %{to: "/iniciar-sesion"}}} = live(conn, ~p"/admin/usuarios")
    end

    test "redirects non-admin (cliente) users to /", %{conn: conn} do
      {conn, _} = cliente_session(conn)
      assert {:error, {:redirect, %{to: "/"}}} = live(conn, ~p"/admin/usuarios")
    end

    test "admin can access users page", %{conn: conn} do
      {conn, _admin} = admin_session(conn)
      assert {:ok, _lv, html} = live(conn, ~p"/admin/usuarios")
      assert html =~ "Usuarios"
    end
  end

  describe "user listing" do
    test "admin sees active users by default", %{conn: conn} do
      {conn, _admin} = admin_session(conn)
      user = insert_user(%{name: "Empleado Visible", role: "empleado", stations: ["cocina"]})

      {:ok, _lv, html} = live(conn, ~p"/admin/usuarios")
      assert html =~ "Empleado Visible"
    end

    test "inactive users are not shown in active filter", %{conn: conn} do
      {conn, admin} = admin_session(conn)
      empleado = insert_user(%{name: "Emp Inactivo", role: "empleado", stations: ["barra"]})
      Accounts.deactivate_user(admin, empleado)

      {:ok, _lv, html} = live(conn, ~p"/admin/usuarios")
      refute html =~ "Emp Inactivo"
    end

    test "set_status_filter 'inactive' shows only inactive users", %{conn: conn} do
      {conn, admin} = admin_session(conn)
      empleado = insert_user(%{name: "Emp Inactivo Ver", role: "empleado", stations: ["sala"]})
      Accounts.deactivate_user(admin, empleado)

      {:ok, lv, _html} = live(conn, ~p"/admin/usuarios")
      html = render_click(lv, "set_status_filter", %{"status" => "inactive"})
      assert html =~ "Emp Inactivo Ver"
    end

    test "set_status_filter 'active' shows only active users", %{conn: conn} do
      {conn, admin} = admin_session(conn)
      empleado = insert_user(%{name: "Emp Activo Ver", role: "empleado", stations: ["cocina"]})

      {:ok, lv, _html} = live(conn, ~p"/admin/usuarios")
      html = render_click(lv, "set_status_filter", %{"status" => "active"})
      assert html =~ "Emp Activo Ver"
    end
  end

  describe "new_user event" do
    test "opens modal", %{conn: conn} do
      {conn, _admin} = admin_session(conn)
      {:ok, lv, _html} = live(conn, ~p"/admin/usuarios")

      html = render_click(lv, "new_user", %{})
      assert html =~ "Nuevo usuario"
    end
  end

  describe "save_user event" do
    test "creates a user successfully", %{conn: conn} do
      {conn, _admin} = admin_session(conn)
      {:ok, lv, _html} = live(conn, ~p"/admin/usuarios")

      render_click(lv, "new_user", %{})

      html =
        lv
        |> form("#user-form",
          user: %{
            name: "Nuevo Usuario",
            email: "nuevo_user#{System.unique_integer()}@cafe.com",
            role: "admin",
            password: "contraseña123"
          }
        )
        |> render_submit()

      assert html =~ "creado" or !String.contains?(html, "Nuevo usuario")
    end

    test "fails with invalid data and shows errors", %{conn: conn} do
      {conn, _admin} = admin_session(conn)
      {:ok, lv, _html} = live(conn, ~p"/admin/usuarios")

      render_click(lv, "new_user", %{})

      html =
        lv
        |> form("#user-form", user: %{name: "", email: "", role: "admin", password: ""})
        |> render_submit()

      # Form should remain visible with errors
      assert html =~ "Nuevo usuario" or html =~ "en blanco"
    end
  end

  describe "toggle_active" do
    test "admin cannot deactivate themselves", %{conn: conn} do
      {conn, admin} = admin_session(conn)
      {:ok, lv, _html} = live(conn, ~p"/admin/usuarios")

      html = render_click(lv, "toggle_active", %{"id" => to_string(admin.id)})
      assert html =~ "No puedes desactivar tu propia cuenta"
    end

    test "can deactivate another user", %{conn: conn} do
      {conn, _admin} = admin_session(conn)
      empleado = insert_user(%{name: "Emp Toggle", role: "empleado", stations: ["cocina"]})

      {:ok, lv, _html} = live(conn, ~p"/admin/usuarios")

      html = render_click(lv, "toggle_active", %{"id" => to_string(empleado.id)})
      assert html =~ "desactivado" or !html =~ "Emp Toggle"
    end

    test "can activate a deactivated user", %{conn: conn} do
      {conn, admin} = admin_session(conn)
      empleado = insert_user(%{name: "Emp Activar", role: "empleado", stations: ["sala"]})
      Accounts.deactivate_user(admin, empleado)

      {:ok, lv, _html} = live(conn, ~p"/admin/usuarios")

      render_click(lv, "set_status_filter", %{"status" => "inactive"})
      html = render_click(lv, "toggle_active", %{"id" => to_string(empleado.id)})
      assert html =~ "activado"
    end
  end

  describe "edit_user event" do
    test "opens modal with user data for editing", %{conn: conn} do
      {conn, _admin} = admin_session(conn)
      empleado = insert_user(%{name: "Emp Editar", role: "empleado", stations: ["barra"]})

      {:ok, lv, _html} = live(conn, ~p"/admin/usuarios")

      html = render_click(lv, "edit_user", %{"id" => to_string(empleado.id)})
      assert html =~ "Editar usuario"
    end

    test "can save user changes without changing password", %{conn: conn} do
      {conn, _admin} = admin_session(conn)
      empleado = insert_user(%{name: "Emp Editar Pass", role: "empleado", stations: ["cocina"]})

      {:ok, lv, _html} = live(conn, ~p"/admin/usuarios")
      render_click(lv, "edit_user", %{"id" => to_string(empleado.id)})

      html =
        lv
        |> form("#user-form",
          user: %{
            name: "Emp Editado",
            email: "emp_editado#{System.unique_integer()}@cafe.com",
            role: "empleado",
            stations: ["barra"],
            password: ""
          }
        )
        |> render_submit()

      assert html =~ "actualizado" or !String.contains?(html, "Editar usuario")
    end

    test "can save user changes with new password", %{conn: conn} do
      {conn, _admin} = admin_session(conn)
      empleado = insert_user(%{name: "Emp New Pass", role: "empleado", stations: ["sala"]})

      {:ok, lv, _html} = live(conn, ~p"/admin/usuarios")
      render_click(lv, "edit_user", %{"id" => to_string(empleado.id)})

      html =
        lv
        |> form("#user-form",
          user: %{
            name: "Emp New Pass",
            email: empleado.email,
            role: "empleado",
            stations: ["sala"],
            password: "nuevapass123"
          }
        )
        |> render_submit()

      assert html =~ "actualizado" or !String.contains?(html, "Editar usuario")
    end
  end

  describe "close_modal event" do
    test "closes the modal", %{conn: conn} do
      {conn, _admin} = admin_session(conn)
      {:ok, lv, _html} = live(conn, ~p"/admin/usuarios")

      render_click(lv, "new_user", %{})
      html = render_click(lv, "close_modal", %{})
      refute html =~ "user-modal"
    end
  end

  describe "PubSub" do
    test "user_changed PubSub event refreshes the list", %{conn: conn} do
      {conn, _admin} = admin_session(conn)
      {:ok, lv, _html} = live(conn, ~p"/admin/usuarios")

      insert_user(%{name: "Usuario Refresco", role: "empleado", stations: ["sala"]})
      Phoenix.PubSub.broadcast(CRC.PubSub, "admin:users", {:user_changed, %{}})

      html = render(lv)
      assert html =~ "Usuario Refresco"
    end
  end

  describe "inactive users empty state" do
    test "shows empty state when no inactive users", %{conn: conn} do
      {conn, _admin} = admin_session(conn)
      {:ok, lv, _html} = live(conn, ~p"/admin/usuarios")

      html = render_click(lv, "set_status_filter", %{"status" => "inactive"})
      assert html =~ "No hay usuarios inactivos"
    end
  end

  describe "station labels" do
    test "shows station labels in user table", %{conn: conn} do
      {conn, _admin} = admin_session(conn)
      insert_user(%{name: "Emp Barra Label", role: "empleado", stations: ["barra"]})
      insert_user(%{name: "Emp Cocina Label", role: "empleado", stations: ["cocina"]})
      insert_user(%{name: "Emp Sala Label", role: "empleado", stations: ["sala"]})

      {:ok, _lv, html} = live(conn, ~p"/admin/usuarios")
      assert html =~ "Barra"
      assert html =~ "Cocina"
      assert html =~ "Sala"
    end
  end

  describe "lab owner role" do
    test "the new-user form offers «Administrador de laboratorio»", %{conn: conn} do
      {conn, _admin} = admin_session(conn)
      {:ok, view, _html} = live(conn, ~p"/admin/usuarios")

      html = view |> element("#btn-new-user") |> render_click()

      assert html =~ ~s(value="lab")
      assert html =~ "Administrador de laboratorio"
    end

    # Not submitted through the LiveView on purpose: the welcome email the app sends is
    # reported by Swoosh's test adapter to the calling LiveView, which would crash it.
    test "an admin can create the lab owner with role lab and no stations" do
      admin = insert_user(%{name: "Admin Users", role: "admin"})

      assert {:ok, %User{role: "lab", stations: []}} =
               Accounts.create_user(admin, %{
                 name: "Miguel Vera",
                 email: "miguel@laverafilmhouse.test",
                 role: "lab",
                 password: "contraseña123"
               })
    end
  end
end
