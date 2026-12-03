defmodule CRC.Lab.RequestsTest do
  use CRC.DataCase, async: true

  import Swoosh.TestAssertions
  import CRC.E2EFixtures, only: [create_user: 1]

  alias CRC.{Accounts, Lab, Repo}
  alias CRC.Lab.{Request, Requests}

  defp miguel, do: create_user(%{role: "lab", stations: []})
  defp staff, do: create_user(%{role: "empleado", stations: ["sala"]})

  defp service(name), do: Enum.find(Lab.list_services(), &(&1.name =~ name))

  # A confirmed customer account, as if they had registered and clicked the email link.
  defp customer_user(overrides \\ %{}) do
    user =
      create_user(
        Map.merge(
          %{
            role: "cliente",
            stations: [],
            phone: "5512345678",
            email: "c#{System.unique_integer([:positive])}@test.com"
          },
          overrides
        )
      )

    {:ok, user} = Accounts.confirm_user_email(user)
    user
  end

  defp attrs(overrides \\ %{}) do
    Map.merge(
      %{
        "pickup_address" => "Calle Durango 123, Roma Norte",
        "preferred_window" => "por la tarde",
        "notes" => "Timbre 2",
        "rolls" => [
          %{
            "format" => "35mm",
            "service_id" => service("Revelado").id,
            "film_label" => "Portra 400"
          }
        ]
      },
      overrides
    )
  end

  defp tomorrow,
    do: DateTime.utc_now() |> DateTime.add(86_400) |> DateTime.to_date() |> Date.to_iso8601()

  describe "create/2" do
    test "an unconfirmed account cannot ask" do
      user = create_user(%{role: "cliente", stations: [], phone: "5512345678"})
      assert {:error, :unconfirmed} = Requests.create(user, attrs())
    end

    test "staff and the lab owner do not use this form" do
      assert {:error, :forbidden} = Requests.create(staff(), attrs())
      assert {:error, :forbidden} = Requests.create(miguel(), attrs())
    end

    test "creates a pending request tied to the customer's CRM record" do
      user = customer_user()
      assert {:ok, %Request{} = r} = Requests.create(user, attrs())
      assert r.status == "solicitada"
      assert [%{"format" => "35mm", "film_label" => "Portra 400"}] = r.rolls
      assert Repo.get!(CRC.CRM.Customer, r.customer_id).user_id == user.id
    end

    test "validates address, rolls and services" do
      user = customer_user()
      assert {:error, cs} = Requests.create(user, attrs(%{"pickup_address" => " "}))
      assert errors_on(cs)[:pickup_address]

      assert {:error, cs} = Requests.create(user, attrs(%{"rolls" => []}))
      assert errors_on(cs)[:rolls]

      quote_only = Enum.find(Lab.list_services(), & &1.needs_quote)
      bad = [%{"format" => "35mm", "service_id" => quote_only.id}]
      assert {:error, cs} = Requests.create(user, attrs(%{"rolls" => bad}))
      assert errors_on(cs)[:rolls]

      assert {:error, cs} =
               Requests.create(
                 user,
                 attrs(%{"rolls" => [%{"format" => "35mm", "service_id" => "999999"}]})
               )

      assert errors_on(cs)[:rolls]

      too_many = List.duplicate(hd(attrs()["rolls"]), 11)
      assert {:error, cs} = Requests.create(user, attrs(%{"rolls" => too_many}))
      assert errors_on(cs)[:rolls]
    end

    test "limits open requests per customer" do
      user = customer_user()
      for _ <- 1..3, do: {:ok, _} = Requests.create(user, attrs())
      assert {:error, :too_many_open} = Requests.create(user, attrs())
    end

    test "a customer only ever sees their own requests" do
      a = customer_user()
      b = customer_user()
      {:ok, ra} = Requests.create(a, attrs())
      {:ok, customer_a} = CRC.CRM.customer_for_user(a)
      {:ok, customer_b} = CRC.CRM.customer_for_user(b)

      assert [%{id: id}] = Requests.list_for_customer(customer_a.id)
      assert id == ra.id
      assert [] = Requests.list_for_customer(customer_b.id)
    end
  end

  describe "reviewing" do
    setup do
      user = customer_user()
      {:ok, r} = Requests.create(user, attrs())
      %{user: user, request: r, m: miguel()}
    end

    test "only lab managers can decide", %{request: r} do
      assert {:error, :forbidden} =
               Requests.accept(staff(), r.id, %{"scheduled_on" => tomorrow()})

      assert {:error, :forbidden} = Requests.reject(staff(), r.id, %{})
      assert {:error, :forbidden} = Requests.register_pickup(staff(), r.id)
    end

    test "accept schedules the visit and is idempotent", %{request: r, m: m} do
      assert :ok =
               Requests.accept(m, r.id, %{
                 "scheduled_on" => tomorrow(),
                 "response_note" => "Paso en la tarde"
               })

      got = Requests.get!(r.id)
      assert got.status == "aceptada"
      assert got.decided_by_id == m.id
      assert got.response_note == "Paso en la tarde"

      assert {:error, :not_pending} = Requests.accept(m, r.id, %{"scheduled_on" => tomorrow()})
      assert {:error, :not_pending} = Requests.reject(m, r.id, %{})
    end

    test "needs a valid date that is not in the past", %{request: r, m: m} do
      assert {:error, :invalid_date} = Requests.accept(m, r.id, %{})
      assert {:error, :invalid_date} = Requests.accept(m, r.id, %{"scheduled_on" => "mañana"})
      assert {:error, :date_in_past} = Requests.accept(m, r.id, %{"scheduled_on" => "2020-01-01"})
      assert Requests.get!(r.id).status == "solicitada"
    end

    test "reject closes it", %{request: r, m: m} do
      assert :ok = Requests.reject(m, r.id, %{"response_note" => "Fuera de zona"})
      assert %{status: "rechazada", response_note: "Fuera de zona"} = Requests.get!(r.id)
    end

    test "the customer can cancel until the rolls are collected", %{request: r, user: user, m: m} do
      assert :ok = Requests.cancel(user, r.id)
      assert Requests.get!(r.id).status == "cancelada"
      assert {:error, :not_cancellable} = Requests.cancel(user, r.id)
      assert {:error, :not_pending} = Requests.accept(m, r.id, %{"scheduled_on" => tomorrow()})
    end

    test "nobody else can cancel someone's request", %{request: r} do
      assert {:error, :not_cancellable} = Requests.cancel(customer_user(), r.id)
      assert Requests.get!(r.id).status == "solicitada"
    end

    test "counts what is waiting for the lab owner", %{m: m, request: r} do
      assert Requests.count_pending() >= 1
      :ok = Requests.reject(m, r.id, %{})
      assert Requests.count_pending() == 0
    end
  end

  describe "register_pickup/2" do
    setup do
      user = customer_user()
      {:ok, r} = Requests.create(user, attrs())
      m = miguel()
      :ok = Requests.accept(m, r.id, %{"scheduled_on" => tomorrow()})
      %{request: r, m: m, user: user}
    end

    test "creates one bag with a code, as picked up from home", %{request: r, m: m} do
      assert {:ok, order} = Requests.register_pickup(m, r.id)
      assert order.code =~ ~r/^LV-/
      assert order.origin == "domicilio"
      assert order.status == "recogido"
      assert order.pickup_address == "Calle Durango 123, Roma Norte"
      assert [%{film_label: "Portra 400"}] = order.rolls

      done = Requests.get!(r.id)
      assert done.status == "completada"
      assert done.lab_order_id == order.id
    end

    test "a second tap does not create a second bag", %{request: r, m: m} do
      {:ok, _} = Requests.register_pickup(m, r.id)
      assert {:error, :not_scheduled} = Requests.register_pickup(m, r.id)
      assert Repo.aggregate(CRC.Lab.Order, :count) == 1
    end

    test "only a scheduled request can be collected", %{m: m, user: user} do
      {:ok, pending} = Requests.create(user, attrs())
      assert {:error, :not_scheduled} = Requests.register_pickup(m, pending.id)
    end

    test "the request goes back to scheduled when the bag cannot be created", %{request: r, m: m} do
      # An extra that was deactivated after the request was made invalidates the roll.
      inactive = Lab.list_services() |> Enum.find(&(&1.kind == "extra"))

      Requests.get!(r.id)
      |> Ecto.Changeset.change(
        rolls: [%{"format" => "35mm", "service_id" => 0, "extra_ids" => [inactive.id]}]
      )
      |> Repo.update!()

      assert {:error, _} = Requests.register_pickup(m, r.id)
      assert Requests.get!(r.id).status == "aceptada"
    end
  end

  describe "emails" do
    setup do
      Process.put(:lab_notifications, :sync)
      :ok
    end

    test "a new request alerts the lab owner, acceptance tells the customer" do
      m = miguel()
      user = customer_user()
      {:ok, r} = Requests.create(user, attrs())

      assert_email_sent(fn email ->
        assert email.to == [{m.name, m.email}]
        assert email.subject =~ "Nueva solicitud"
        assert email.text_body =~ "/laboratorio/solicitudes"
      end)

      :ok = Requests.accept(m, r.id, %{"scheduled_on" => tomorrow()})

      assert_email_sent(fn email ->
        assert email.to == [{user.name, user.email}]
        assert email.subject =~ "Aceptamos tu solicitud"
        assert email.text_body =~ "/mi-cuenta"
      end)
    end

    test "rejection tells the customer why, HTML-escaped" do
      m = miguel()
      user = customer_user()
      Process.put(:lab_notifications, :off)
      {:ok, r} = Requests.create(user, attrs())
      Process.put(:lab_notifications, :sync)
      :ok = Requests.reject(m, r.id, %{"response_note" => "<b>Fuera</b> de zona"})

      assert_email_sent(fn email ->
        assert email.subject =~ "Sobre tu solicitud"
        refute email.html_body =~ "<b>Fuera</b>"
        assert email.html_body =~ "&lt;b&gt;Fuera&lt;/b&gt;"
      end)
    end
  end
end
