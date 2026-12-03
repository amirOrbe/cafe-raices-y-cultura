defmodule CRCWeb.CustomerFlowTest do
  use CRCWeb.ConnCase, async: false

  import Ecto.Query, only: [from: 2]
  import Phoenix.LiveViewTest
  import CRC.E2EFixtures, only: [create_user: 1, auth_conn: 2]

  alias CRC.{Accounts, Lab, Repo}
  alias CRC.Accounts.User
  alias CRC.Lab.Requests

  defp service(name), do: Enum.find(Lab.list_services(), &(&1.name =~ name))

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

  defp request_attrs do
    %{
      "pickup_address" => "Calle Durango 123, Roma Norte",
      "rolls" => [%{"format" => "35mm", "service_id" => service("Revelado").id}]
    }
  end

  defp tomorrow,
    do: DateTime.utc_now() |> DateTime.add(86_400) |> DateTime.to_date() |> Date.to_iso8601()

  describe "sign-up page" do
    test "shows the form and links from the login page", %{conn: conn} do
      html = conn |> get(~p"/registro") |> html_response(200)
      assert html =~ "Crea tu cuenta"
      assert html =~ ~s(name="user[email]")
      assert html =~ ~s(type="password")

      assert conn |> get(~p"/iniciar-sesion") |> html_response(200) =~ "/registro"
    end

    test "re-renders with field errors on bad input", %{conn: conn} do
      conn =
        post(conn, ~p"/registro", %{
          "user" => %{"name" => "", "email" => "x", "phone" => "1", "password" => "a"}
        })

      html = html_response(conn, 422)
      assert html =~ "tiene formato inválido"
      assert html =~ "debe tener al menos 8 caracteres"
      assert html =~ "debe tener entre 10 y 15 dígitos"
    end

    test "creates the account and asks to check the email", %{conn: conn} do
      conn =
        post(conn, ~p"/registro", %{
          "user" => %{
            "name" => "Nuevo Cliente",
            "email" => "nuevo@test.com",
            "phone" => "5512345678",
            "password" => "contraseña123"
          }
        })

      assert redirected_to(conn) == "/registro/enviado"

      assert conn |> recycle() |> get("/registro/enviado") |> html_response(200) =~
               "Revisa tu correo"

      user = Repo.get_by!(User, email: "nuevo@test.com")
      assert user.role == "cliente"
      assert is_nil(user.confirmed_at)
    end

    test "a taken email gets the same page, with no hint it exists", %{conn: conn} do
      existing = customer_user()

      conn =
        post(conn, ~p"/registro", %{
          "user" => %{
            "name" => "Otra Persona",
            "email" => existing.email,
            "phone" => "5598765432",
            "password" => "contraseña123"
          }
        })

      assert redirected_to(conn) == "/registro/enviado"
      html = conn |> recycle() |> get("/registro/enviado") |> html_response(200)
      assert html =~ "Revisa tu correo"
      refute html =~ "ya está en uso"
    end

    test "a filled honeypot looks like success but creates nothing", %{conn: conn} do
      conn =
        post(conn, ~p"/registro", %{
          "user" => %{
            "name" => "Bot",
            "email" => "bot@test.com",
            "phone" => "5512345678",
            "password" => "contraseña123",
            "website" => "http://spam.example"
          }
        })

      assert redirected_to(conn) == "/registro/enviado"
      assert is_nil(Repo.get_by(User, email: "bot@test.com"))
    end

    test "the role in the form is ignored", %{conn: conn} do
      post(conn, ~p"/registro", %{
        "user" => %{
          "name" => "Intruso",
          "email" => "intruso@test.com",
          "phone" => "5512345678",
          "password" => "contraseña123",
          "role" => "admin"
        }
      })

      assert Repo.get_by!(User, email: "intruso@test.com").role == "cliente"
    end

    test "signed-in customers are sent to their account", %{conn: conn} do
      conn = conn |> auth_conn(customer_user()) |> get(~p"/registro")
      assert redirected_to(conn) == "/mi-cuenta"
    end
  end

  describe "login" do
    test "a customer lands on /mi-cuenta", %{conn: conn} do
      user = customer_user(%{password: "contraseña123"})

      conn =
        post(conn, ~p"/iniciar-sesion", %{"email" => user.email, "password" => "contraseña123"})

      assert redirected_to(conn) == "/mi-cuenta"
    end
  end

  describe "/mi-cuenta" do
    test "requires a customer session", %{conn: conn} do
      assert redirected_to(get(conn, ~p"/mi-cuenta")) == "/iniciar-sesion"

      staff = create_user(%{role: "empleado", stations: ["sala"]})
      assert redirected_to(get(auth_conn(conn, staff), ~p"/mi-cuenta")) == "/"

      lab = create_user(%{role: "lab", stations: []})
      assert redirected_to(get(auth_conn(conn, lab), ~p"/mi-cuenta")) == "/laboratorio"
    end

    test "an unconfirmed account is asked to confirm and cannot see the request form", %{
      conn: conn
    } do
      user = create_user(%{role: "cliente", stations: [], phone: "5512345678"})
      {:ok, _view, html} = live(auth_conn(conn, user), ~p"/mi-cuenta")

      assert html =~ "Confirma tu correo"
      assert html =~ "Reenviar correo"
      refute html =~ "Enviar solicitud"
    end

    test "a confirmed customer can send a request and sees it listed", %{conn: conn} do
      user = customer_user()
      {:ok, view, html} = live(auth_conn(conn, user), ~p"/mi-cuenta")
      assert html =~ "Pedir que pasemos por tus rollos"

      html =
        view
        |> form("#request-form", %{
          "request" => %{
            "pickup_address" => "Calle Durango 123, Roma Norte",
            "rolls" => %{"0" => %{"format" => "35mm", "service_id" => service("Revelado").id}}
          }
        })
        |> render_submit()

      assert html =~ "Tus solicitudes"
      assert html =~ "Esperando respuesta"
      assert html =~ "Calle Durango 123"
    end

    test "shows form errors without losing what was typed", %{conn: conn} do
      {:ok, view, _} = live(auth_conn(conn, customer_user()), ~p"/mi-cuenta")

      html =
        view
        |> form("#request-form", %{
          "request" => %{"pickup_address" => "x", "preferred_window" => "tardes"}
        })
        |> render_submit()

      assert html =~ "escribe la dirección completa"
      assert html =~ "elige el servicio de cada rollo"
      assert html =~ "tardes"
    end

    test "rolls can be added and removed, with a live estimate", %{conn: conn} do
      {:ok, view, _} = live(auth_conn(conn, customer_user()), ~p"/mi-cuenta")

      html = render_click(view, "add_roll", %{})
      assert html =~ "Rollo 2"

      html = render_click(view, "remove_roll", %{"key" => "1"})
      refute html =~ "Rollo 2"
      refute html =~ "Quitar este rollo"
    end

    test "never shows another customer's requests or bags", %{conn: conn} do
      mine = customer_user()
      other = customer_user()

      {:ok, theirs} =
        Requests.create(
          other,
          Map.put(request_attrs(), "pickup_address", "Dirección secreta 999")
        )

      {:ok, customer} = CRC.CRM.customer_for_user(other)

      {:ok, order} =
        Lab.create_order(
          create_user(%{role: "lab", stations: []}),
          %{"customer_id" => customer.id, "origin" => "mostrador"},
          [%{"format" => "35mm", "service_id" => service("Revelado").id}]
        )

      {:ok, _view, html} = live(auth_conn(conn, mine), ~p"/mi-cuenta")
      refute html =~ "Dirección secreta"
      refute html =~ order.code
      refute html =~ "request-#{theirs.id}"
    end

    test "a customer can cancel their own request", %{conn: conn} do
      user = customer_user()
      {:ok, r} = Requests.create(user, request_attrs())

      {:ok, view, _} = live(auth_conn(conn, user), ~p"/mi-cuenta")
      html = render_click(view, "cancel_request", %{"id" => to_string(r.id)})

      assert html =~ "Solicitud cancelada"
      assert Requests.get!(r.id).status == "cancelada"
    end
  end

  describe "lab requests screen" do
    setup do
      %{m: create_user(%{role: "lab", stations: []})}
    end

    test "customers and counter staff cannot open it", %{conn: conn} do
      assert redirected_to(get(auth_conn(conn, customer_user()), ~p"/laboratorio/solicitudes")) ==
               "/"

      staff = create_user(%{role: "empleado", stations: ["sala"]})

      assert {:error, {:live_redirect, %{to: "/laboratorio"}}} =
               live(auth_conn(conn, staff), ~p"/laboratorio/solicitudes")
    end

    test "the lab owner accepts a request with a date", %{conn: conn, m: m} do
      {:ok, r} = Requests.create(customer_user(), request_attrs())
      {:ok, view, html} = live(auth_conn(conn, m), ~p"/laboratorio/solicitudes")
      assert html =~ "Por revisar"

      html =
        view
        |> form("#decide-#{r.id}", %{
          "scheduled_on" => tomorrow(),
          "response_note" => "Paso en la tarde"
        })
        |> render_submit(%{"decision" => "accept"})

      assert html =~ "Solicitud aceptada"
      assert html =~ "Ya recogí los rollos"
      assert Requests.get!(r.id).status == "aceptada"
    end

    test "rejects with a reason", %{conn: conn, m: m} do
      {:ok, r} = Requests.create(customer_user(), request_attrs())
      {:ok, view, _} = live(auth_conn(conn, m), ~p"/laboratorio/solicitudes")

      view
      |> form("#decide-#{r.id}", %{"response_note" => "Fuera de zona"})
      |> render_submit(%{"decision" => "reject"})

      assert %{status: "rechazada", response_note: "Fuera de zona"} = Requests.get!(r.id)
    end

    test "a past date is refused with a clear message", %{conn: conn, m: m} do
      {:ok, r} = Requests.create(customer_user(), request_attrs())
      {:ok, view, _} = live(auth_conn(conn, m), ~p"/laboratorio/solicitudes")

      html =
        view
        |> form("#decide-#{r.id}", %{"scheduled_on" => "2020-01-01"})
        |> render_submit(%{"decision" => "accept"})

      assert html =~ "Esa fecha ya pasó"
      assert Requests.get!(r.id).status == "solicitada"
    end

    test "registering the pickup creates the bag and opens it", %{conn: conn, m: m} do
      {:ok, r} = Requests.create(customer_user(), request_attrs())
      :ok = Requests.accept(m, r.id, %{"scheduled_on" => tomorrow()})

      {:ok, view, _} = live(auth_conn(conn, m), ~p"/laboratorio/solicitudes")

      assert {:error, {:live_redirect, %{to: "/laboratorio/" <> id}}} =
               render_click(view, "register_pickup", %{"id" => to_string(r.id)})

      order = Lab.get_order!(String.to_integer(id))
      assert order.origin == "domicilio"
      assert order.status == "recogido"
    end

    test "the board announces pending requests to the lab owner", %{conn: conn, m: m} do
      {:ok, _} = Requests.create(customer_user(), request_attrs())
      {:ok, _view, html} = live(auth_conn(conn, m), ~p"/laboratorio")
      assert html =~ "1 solicitud de recolección por revisar"
    end
  end

  describe "sign-up throttle" do
    test "cuts off an IP after 40 attempts in the window, other IPs are unaffected" do
      conn_for = fn ip ->
        Phoenix.ConnTest.build_conn() |> Plug.Conn.put_req_header("fly-client-ip", ip)
      end

      noisy = conn_for.("203.0.113.77")

      for _ <- 1..40, do: assert(:ok = CRCWeb.RegistrationThrottle.reserve(noisy))
      assert :error = CRCWeb.RegistrationThrottle.reserve(noisy)
      assert :ok = CRCWeb.RegistrationThrottle.reserve(conn_for.("203.0.113.78"))
    end
  end

  describe "sign-up page after redirect" do
    test "reloading the confirmation page does not sign up again, and a bare visit goes back to the form",
         %{conn: conn} do
      conn =
        post(conn, ~p"/registro", %{
          "user" => %{
            "name" => "Recarga",
            "email" => "recarga@test.com",
            "phone" => "5512345678",
            "password" => "contraseña123"
          }
        })

      assert redirected_to(conn) == "/registro/enviado"
      assert redirected_to(get(build_conn(), "/registro/enviado")) == "/registro"
    end
  end

  describe "email case" do
    test "people can log in with any capitalisation, and the form never stores capitals", %{
      conn: conn
    } do
      {:ok, :sent} =
        Accounts.register_customer(%{
          "name" => "Ana",
          "email" => "Ana.Lopez@Gmail.com",
          "phone" => "5512345678",
          "password" => "contraseña123"
        })

      assert Repo.get_by!(User, email: "ana.lopez@gmail.com")

      for typed <- ["Ana.Lopez@Gmail.com", "ana.lopez@gmail.com", "  ANA.LOPEZ@GMAIL.COM "] do
        assert {:ok, %User{}} = Accounts.authenticate_user(typed, "contraseña123")
      end

      conn =
        post(conn, ~p"/iniciar-sesion", %{
          "email" => "Ana.Lopez@Gmail.com",
          "password" => "contraseña123"
        })

      assert redirected_to(conn) == "/mi-cuenta"
    end

    test "staff with a mixed-case stored email can still log in", %{conn: _conn} do
      create_user(%{
        role: "empleado",
        stations: ["sala"],
        email: "Mesero.Mixto@Cafe.com",
        password: "contraseña123"
      })

      assert {:ok, _} = Accounts.authenticate_user("mesero.mixto@cafe.com", "contraseña123")
    end

    test "two accounts cannot differ only by capitals" do
      create_user(%{role: "empleado", stations: ["sala"], email: "Doble@Cafe.com"})

      assert {:error, _} =
               %User{}
               |> User.registration_changeset(%{
                 "name" => "Otra",
                 "email" => "doble@cafe.com",
                 "phone" => "5512345678",
                 "password" => "contraseña123"
               })
               |> Repo.insert()
    end

    test "password reset finds the account whatever the capitals" do
      user = create_user(%{role: "cliente", stations: [], email: "Reset.Caps@Test.com"})
      assert :ok = Accounts.request_password_reset("reset.caps@TEST.com")
      assert Accounts.get_user_by_email("RESET.caps@test.com").id == user.id
    end

    test "registering again with other capitals is the already-registered path, not a second account" do
      attrs = %{
        "name" => "Ana",
        "email" => "ana2@test.com",
        "phone" => "5512345678",
        "password" => "contraseña123"
      }

      assert {:ok, :sent} = Accounts.register_customer(attrs)
      assert {:ok, :sent} = Accounts.register_customer(%{attrs | "email" => "ANA2@Test.com"})

      assert Repo.aggregate(
               from(u in User, where: fragment("lower(?)", u.email) == "ana2@test.com"),
               :count
             ) == 1
    end
  end

  describe "per-address email limit" do
    test "stops sending after 3 emails to the same address within the hour, without telling anyone" do
      attrs = %{
        "name" => "Spam",
        "email" => "victima@test.com",
        "phone" => "5512345678",
        "password" => "contraseña123"
      }

      for _ <- 1..6, do: assert({:ok, :sent} = Accounts.register_customer(attrs))

      # Allow the async sends to land, then count what actually went out.
      Process.sleep(300)
      assert length(drain_emails()) == 3
    end
  end

  defp drain_emails(acc \\ []) do
    receive do
      {:email, email} -> drain_emails([email | acc])
    after
      0 -> acc
    end
  end

  describe "La Vera Film House in the site menu" do
    defp vera_href(html),
      do:
        Regex.scan(~r/href="([^"]+)"[^>]*>\s*La Vera Film House/, html)
        |> Enum.map(&Enum.at(&1, 1))
        |> Enum.uniq()

    test "visitors are invited to create an account", %{conn: conn} do
      html = conn |> get(~p"/") |> html_response(200)
      assert vera_href(html) == ["/registro"]
    end

    test "customers go to their account and see no staff tools", %{conn: conn} do
      html = conn |> auth_conn(customer_user()) |> get(~p"/") |> html_response(200)

      assert vera_href(html) == ["/mi-cuenta"]
      assert html =~ "Mi cuenta"
      refute html =~ "Bitácora de Turno"
      refute html =~ ~s(href="/mesa")
      refute html =~ ~s(href="/mi-perfil")
    end

    test "the lab owner and staff go to the lab", %{conn: conn} do
      lab = create_user(%{role: "lab", stations: []})

      assert conn |> auth_conn(lab) |> get(~p"/") |> html_response(200) |> vera_href() == [
               "/laboratorio"
             ]

      staff = create_user(%{role: "empleado", stations: ["sala"]})

      assert build_conn() |> auth_conn(staff) |> get(~p"/") |> html_response(200) |> vera_href() ==
               ["/laboratorio"]
    end
  end
end
