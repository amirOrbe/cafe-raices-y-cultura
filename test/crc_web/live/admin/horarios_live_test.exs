defmodule CRCWeb.Admin.HorariosLiveTest do
  use CRCWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  alias CRC.HR

  # ---------------------------------------------------------------------------
  # Helpers
  # ---------------------------------------------------------------------------

  defp insert_user(overrides \\ %{}) do
    attrs =
      Map.merge(
        %{
          name: "Test User",
          email: "hor#{System.unique_integer()}@cafe.com",
          role: "empleado",
          stations: ["sala"],
          password: "contraseña123"
        },
        overrides
      )

    {:ok, user} =
      %CRC.Accounts.User{}
      |> CRC.Accounts.User.changeset(attrs)
      |> CRC.Repo.insert()

    user
  end

  defp admin_conn(conn) do
    admin = insert_user(%{role: "admin", stations: []})
    conn = init_test_session(conn, %{"user_id" => admin.id})
    {conn, admin}
  end

  defp employee_conn(conn) do
    user = insert_user()
    conn = init_test_session(conn, %{"user_id" => user.id})
    {conn, user}
  end

  # ===========================================================================
  # Access control
  # ===========================================================================

  describe "access control" do
    test "GIVEN unauthenticated user WHEN visiting /admin/horarios THEN redirects",
         %{conn: conn} do
      assert {:error, {:redirect, _}} = live(conn, ~p"/admin/horarios")
    end

    test "GIVEN authenticated empleado WHEN visiting /admin/horarios THEN redirected",
         %{conn: conn} do
      {conn, _user} = employee_conn(conn)
      assert {:error, {:redirect, _}} = live(conn, ~p"/admin/horarios")
    end

    test "GIVEN admin WHEN visiting /admin/horarios THEN page loads",
         %{conn: conn} do
      {conn, _admin} = admin_conn(conn)
      assert {:ok, _lv, html} = live(conn, ~p"/admin/horarios")
      assert html =~ "Horarios"
    end
  end

  # ===========================================================================
  # Grid
  # ===========================================================================

  # A user already on the schedule grid; returns {user, member}.
  defp insert_member(overrides \\ %{}) do
    user = insert_user(overrides)
    {:ok, member} = HR.add_user_to_schedule(user.id)
    {user, member}
  end

  defp cell(lv, member, day),
    do:
      element(
        lv,
        ~s(button[phx-click="edit_cell"][phx-value-member="#{member.id}"][phx-value-day="#{day}"])
      )

  defp open_cell(lv, member, day), do: lv |> cell(member, day) |> render_click()

  describe "grid" do
    test "GIVEN nobody on the schedule WHEN mounting THEN empty state invites to add people",
         %{conn: conn} do
      {conn, _admin} = admin_conn(conn)
      insert_user(%{name: "Fuera Del Horario"})

      {:ok, _lv, html} = live(conn, ~p"/admin/horarios")
      assert html =~ "Todavía no hay nadie en el horario"
      refute html =~ "Fuera"
    end

    test "GIVEN people on the schedule WHEN mounting THEN each is a row with Off by default",
         %{conn: conn} do
      {conn, _admin} = admin_conn(conn)
      {_user, member} = insert_member(%{name: "Kako Ramírez"})
      insert_user(%{name: "Otro Empleado"})

      {:ok, lv, html} = live(conn, ~p"/admin/horarios")
      assert html =~ "Kako"
      refute html =~ "Otro"
      assert lv |> cell(member, 1) |> render() =~ "Off"
    end

    test "GIVEN a member whose account was deactivated WHEN mounting THEN hidden",
         %{conn: conn} do
      {conn, _admin} = admin_conn(conn)
      {user, _member} = insert_member(%{name: "Inactivo Oculto"})
      user |> Ecto.Changeset.change(is_active: false) |> CRC.Repo.update!()

      {:ok, _lv, html} = live(conn, ~p"/admin/horarios")
      refute html =~ "Inactivo"
    end

    test "GIVEN existing schedules WHEN mounting THEN cells show the admin's shorthand",
         %{conn: conn} do
      {conn, _admin} = admin_conn(conn)
      user = insert_user()

      HR.set_work_schedules(user.id, [
        %{day_of_week: 1, start_time: ~T[17:00:00], end_time: ~T[21:00:00]},
        %{day_of_week: 2, label: "Apoyo"}
      ])

      {:ok, member} = HR.add_user_to_schedule(user.id)
      {:ok, lv, _html} = live(conn, ~p"/admin/horarios")
      assert lv |> cell(member, 1) |> render() =~ "5 a 9"
      assert lv |> cell(member, 2) |> render() =~ "Apoyo"
    end

    test "GIVEN two people share a first name THEN rows add an initial",
         %{conn: conn} do
      {conn, _admin} = admin_conn(conn)
      insert_member(%{name: "Diego Ruiz"})
      HR.add_guest_to_schedule("Diego Mata")

      {:ok, _lv, html} = live(conn, ~p"/admin/horarios")
      assert html =~ "Diego R."
      assert html =~ "Diego M."
    end
  end

  describe "adding people" do
    test "GIVEN an employee with an account WHEN searched and picked THEN added and editing Monday",
         %{conn: conn} do
      {conn, _admin} = admin_conn(conn)
      user = insert_user(%{name: "André Salinas"})
      insert_user(%{role: "cliente", name: "Andrea Cliente"})

      {:ok, lv, _html} = live(conn, ~p"/admin/horarios")
      lv |> element("#open-add-person") |> render_click()

      # Accent-insensitive search; clients never appear
      html = lv |> form("#add-person-form", %{q: "andre"}) |> render_change()
      assert html =~ "André Salinas"
      refute html =~ "Andrea Cliente"

      html =
        lv
        |> element(~s(button[phx-click="add_user"][phx-value-id="#{user.id}"]))
        |> render_click()

      assert [%{user_id: user_id}] = HR.list_schedule_members()
      assert user_id == user.id
      assert html =~ "André · Lunes"
    end

    test "GIVEN a name with no account WHEN added THEN appears without creating a user",
         %{conn: conn} do
      {conn, _admin} = admin_conn(conn)
      users_before = CRC.Repo.aggregate(CRC.Accounts.User, :count)

      {:ok, lv, _html} = live(conn, ~p"/admin/horarios")
      lv |> element("#open-add-person") |> render_click()
      html = lv |> form("#add-person-form", %{q: "  Juniiior  "}) |> render_change()
      assert html =~ "Agregar «Juniiior» sin cuenta"

      html = lv |> element("#add-guest") |> render_click()

      assert html =~ "Juniiior · Lunes"
      assert [%{user_id: nil, name: "Juniiior"}] = HR.list_schedule_members()
      assert CRC.Repo.aggregate(CRC.Accounts.User, :count) == users_before

      # Their shifts save like anyone else's
      lv |> form("#shift-cell-form", %{text: "10 a 2"}) |> render_submit()
      [member] = HR.list_schedule_members()
      assert %{1 => %{start_time: ~T[10:00:00]}} = schedules_by_day(member)
    end

    test "GIVEN the search matches one account WHEN pressing Enter THEN that account is added",
         %{conn: conn} do
      {conn, _admin} = admin_conn(conn)
      user = insert_user(%{name: "Eréndira López"})

      {:ok, lv, _html} = live(conn, ~p"/admin/horarios")
      lv |> element("#open-add-person") |> render_click()
      lv |> form("#add-person-form", %{q: "erend"}) |> render_submit()

      assert [%{user_id: user_id}] = HR.list_schedule_members()
      assert user_id == user.id
    end

    test "GIVEN someone already on the schedule WHEN searching THEN not offered again",
         %{conn: conn} do
      {conn, _admin} = admin_conn(conn)
      insert_member(%{name: "Paulo Pérez"})
      HR.add_guest_to_schedule("Kako")

      {:ok, lv, _html} = live(conn, ~p"/admin/horarios")
      lv |> element("#open-add-person") |> render_click()

      refute lv |> form("#add-person-form", %{q: "paulo"}) |> render_change() =~
               "Paulo Pérez</span>"

      refute has_element?(lv, "#add-guest[phx-value-name='Paulo']")
      lv |> form("#add-person-form", %{q: "kako"}) |> render_change()
      refute has_element?(lv, "#add-guest")
    end
  end

  describe "removing people" do
    test "GIVEN a person WHEN removed from the schedule THEN row and shifts go, account stays",
         %{conn: conn} do
      {conn, _admin} = admin_conn(conn)
      {user, member} = insert_member(%{name: "Ere Torres"})
      HR.put_day_schedule(member.id, 2, "5 a 9")

      {:ok, lv, _html} = live(conn, ~p"/admin/horarios")

      lv
      |> element(~s(button[phx-click="toggle_person"][phx-value-member="#{member.id}"]))
      |> render_click()

      lv |> element(~s(button[phx-click="ask_remove"])) |> render_click()
      html = lv |> element(~s(button[phx-click="remove_member"])) |> render_click()

      assert html =~ "ya no está en el horario"
      refute has_element?(lv, "#member-#{member.id}")
      assert HR.list_schedule_members() == []
      assert HR.list_work_schedules(user.id) == []
      assert CRC.Repo.get(CRC.Accounts.User, user.id)
    end
  end

  defp schedules_by_day(member) do
    member.id |> List.wrap() |> HR.work_schedule_grid() |> Map.new(fn {{_, d}, s} -> {d, s} end)
  end

  describe "editing a cell" do
    test "GIVEN a cell WHEN tapped THEN inline editor opens for that person and day",
         %{conn: conn} do
      {conn, _admin} = admin_conn(conn)
      {_user, member} = insert_member(%{name: "Paulo"})
      {:ok, lv, _html} = live(conn, ~p"/admin/horarios")

      html = open_cell(lv, member, 2)
      assert html =~ "Paulo · Martes"
      assert has_element?(lv, "#shift-cell-input")

      # Tapping the same cell again closes it
      open_cell(lv, member, 2)
      refute has_element?(lv, "#shift-cell-input")
    end

    test "GIVEN typed text WHEN previewing THEN the resolved hours are shown",
         %{conn: conn} do
      {conn, _admin} = admin_conn(conn)
      {_user, member} = insert_member()
      {:ok, lv, _html} = live(conn, ~p"/admin/horarios")
      open_cell(lv, member, 1)

      html = lv |> form("#shift-cell-form", %{text: "5 a 9"}) |> render_change()
      assert html =~ "17:00 a 21:00"
      assert html =~ "4 h"
    end

    test "GIVEN hours WHEN saving THEN stored and editor moves to the next day",
         %{conn: conn} do
      {conn, _admin} = admin_conn(conn)
      {user, member} = insert_member(%{name: "Ere"})
      {:ok, lv, _html} = live(conn, ~p"/admin/horarios")
      open_cell(lv, member, 1)

      html = lv |> form("#shift-cell-form", %{text: "5 a 9"}) |> render_submit()

      assert %{start_time: ~T[17:00:00], end_time: ~T[21:00:00]} =
               HR.get_schedule_for_day(user.id, 1)

      assert html =~ "Ere · Martes"
      assert lv |> cell(member, 1) |> render() =~ "5 a 9"
    end

    test "GIVEN a label WHEN saving THEN stored without hours",
         %{conn: conn} do
      {conn, _admin} = admin_conn(conn)
      {user, member} = insert_member()
      {:ok, lv, _html} = live(conn, ~p"/admin/horarios")
      open_cell(lv, member, 6)

      lv |> form("#shift-cell-form", %{text: "Caffenol"}) |> render_submit()

      assert %{label: "Caffenol", start_time: nil} = HR.get_schedule_for_day(user.id, 6)
    end

    test "GIVEN an invalid shift WHEN saving THEN error shown and nothing stored",
         %{conn: conn} do
      {conn, _admin} = admin_conn(conn)
      {user, member} = insert_member()
      {:ok, lv, _html} = live(conn, ~p"/admin/horarios")
      open_cell(lv, member, 3)

      html = lv |> form("#shift-cell-form", %{text: "9pm a 2am"}) |> render_submit()

      assert html =~ "medianoche"
      assert html =~ "Miércoles"
      assert HR.get_schedule_for_day(user.id, 3) == nil
    end

    test "GIVEN an existing shift WHEN the Off chip is tapped THEN the day is cleared",
         %{conn: conn} do
      {conn, _admin} = admin_conn(conn)
      {user, member} = insert_member()
      HR.put_day_schedule(member.id, 4, "10 a 2")

      {:ok, lv, _html} = live(conn, ~p"/admin/horarios")
      open_cell(lv, member, 4)
      lv |> element(~s(button[phx-click="quick"][phx-value-text="Off"])) |> render_click()

      assert HR.get_schedule_for_day(user.id, 4) == nil
      assert lv |> cell(member, 4) |> render() =~ "Off"
    end

    test "GIVEN Sunday WHEN saving THEN editor closes",
         %{conn: conn} do
      {conn, _admin} = admin_conn(conn)
      {_user, member} = insert_member()
      {:ok, lv, _html} = live(conn, ~p"/admin/horarios")
      open_cell(lv, member, 7)

      lv |> form("#shift-cell-form", %{text: "9 a 3"}) |> render_submit()
      refute has_element?(lv, "#shift-cell-input")
    end
  end

  describe "share button" do
    test "GIVEN shifts WHEN rendering THEN the share data lists only people with shifts",
         %{conn: conn} do
      {conn, _admin} = admin_conn(conn)
      {_u, member} = insert_member(%{name: "Kako"})
      insert_member(%{name: "Sin Turnos"})
      HR.put_day_schedule(member.id, 1, "9 a 9")

      {:ok, lv, _html} = live(conn, ~p"/admin/horarios")

      data =
        lv
        |> element("#share-schedule")
        |> render()
        |> LazyHTML.from_fragment()
        |> LazyHTML.attribute("data-schedule")
        |> hd()
        |> Jason.decode!()

      assert [%{"name" => "Kako", "cells" => [%{"hours" => "9 a 9"} | _]}] = data["rows"]
    end
  end
end
