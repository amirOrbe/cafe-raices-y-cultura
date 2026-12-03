defmodule CRCWeb.UserAuth do
  @moduledoc """
  Plugs and authentication helpers for controllers and LiveViews.

  ## Usage in controllers (router)

      pipeline :browser do
        plug :fetch_current_user
      end

      pipeline :require_auth do
        plug :require_authenticated_user
      end

  ## Usage in LiveViews

      on_mount {CRCWeb.UserAuth, :fetch_current_user}
      on_mount {CRCWeb.UserAuth, :require_authenticated_user}
      on_mount {CRCWeb.UserAuth, :require_admin}
  """

  import Plug.Conn
  import Phoenix.Controller

  alias CRC.Accounts

  @session_key "user_id"

  # ---------------------------------------------------------------------------
  # Router pipeline plugs
  # ---------------------------------------------------------------------------

  @doc "Loads the current user from the session and assigns it as :current_user."
  def fetch_current_user(conn, _opts) do
    user_id = get_session(conn, @session_key)
    assign(conn, :current_user, user_id && Accounts.get_user(user_id))
  end

  @doc "Redirects to /iniciar-sesion if there is no active session."
  def require_authenticated_user(conn, _opts) do
    if conn.assigns[:current_user] do
      conn
    else
      conn
      |> put_flash(:error, "Debes iniciar sesión para continuar.")
      |> redirect(to: "/iniciar-sesion")
      |> halt()
    end
  end

  @doc "Redirects to home if the user does not have the admin role."
  def require_admin(conn, _opts) do
    case conn.assigns[:current_user] do
      %{role: "admin", is_active: true} ->
        conn

      _ ->
        conn
        |> put_flash(:error, "No tienes permiso para acceder a esta sección.")
        |> redirect(to: "/")
        |> halt()
    end
  end

  @doc """
  Café staff tools: active admins and employees only (an allowlist, so any role added
  later is locked out by default). Customers, the lab owner and deactivated users are
  sent to their own landing page.
  """
  def require_staff(conn, _opts) do
    if staff?(conn.assigns[:current_user]), do: conn, else: deny(conn)
  end

  @doc "Own-profile page: active admins, employees and the lab owner (customers have /mi-cuenta)."
  def require_profile_user(conn, _opts) do
    if profile_user?(conn.assigns[:current_user]), do: conn, else: deny(conn)
  end

  defp deny(conn) do
    conn
    |> put_flash(:error, "No tienes permiso para acceder a esta sección.")
    |> redirect(to: landing_path(conn.assigns[:current_user]))
    |> halt()
  end

  @doc "Customer area (/mi-cuenta): active customer accounts only."
  def require_customer(conn, _opts) do
    if customer?(conn.assigns[:current_user]), do: conn, else: deny(conn)
  end

  @doc "Active customer account."
  def customer?(%{role: "cliente", is_active: true}), do: true
  def customer?(_), do: false

  @doc "Active admin or employee."
  def staff?(%{role: role, is_active: true}) when role in ~w(admin empleado), do: true
  def staff?(_), do: false

  @doc "Active admin, employee or lab owner."
  def profile_user?(%{role: role, is_active: true}) when role in ~w(admin empleado lab), do: true
  def profile_user?(_), do: false

  @doc "Where each kind of user belongs (used when they land somewhere they may not be)."
  def landing_path(%{role: "lab"}), do: "/laboratorio"
  def landing_path(%{role: "cliente"}), do: "/mi-cuenta"
  def landing_path(_), do: "/"

  @doc "Lets lab owner, staff and admins into /laboratorio (active users only)."
  def require_lab_access(conn, _opts) do
    if CRC.Lab.can_access?(conn.assigns[:current_user]) do
      conn
    else
      conn
      |> put_flash(:error, "No tienes permiso para acceder a esta sección.")
      |> redirect(to: "/")
      |> halt()
    end
  end

  @doc "Redirects by role if a session is already active (for the login page)."
  def redirect_if_authenticated(conn, _opts) do
    case conn.assigns[:current_user] do
      %{role: "admin"} ->
        conn |> redirect(to: "/admin") |> halt()

      %{role: "lab"} ->
        conn |> redirect(to: "/laboratorio") |> halt()

      %{role: "cliente"} ->
        conn |> redirect(to: "/mi-cuenta") |> halt()

      %{} ->
        conn |> redirect(to: "/") |> halt()

      _ ->
        conn
    end
  end

  # ---------------------------------------------------------------------------
  # Session management
  # ---------------------------------------------------------------------------

  @doc "Logs in: saves user_id in session and redirects to the user's landing page."
  def log_in_user(conn, user) do
    conn
    |> renew_session()
    |> put_session(@session_key, user.id)
    |> redirect(to: login_landing(user))
  end

  defp login_landing(%{role: "lab"}), do: "/laboratorio"
  defp login_landing(%{role: "cliente"}), do: "/mi-cuenta"
  defp login_landing(_), do: "/admin"

  @doc "Logs out: clears the session and redirects to home."
  def log_out_user(conn) do
    conn
    |> renew_session()
    |> redirect(to: "/")
  end

  # ---------------------------------------------------------------------------
  # on_mount callbacks for LiveViews
  # ---------------------------------------------------------------------------

  @doc false
  def on_mount(:fetch_current_user, _params, session, socket) do
    {:cont, assign_current_user(socket, session)}
  end

  def on_mount(:require_authenticated_user, _params, session, socket) do
    socket = assign_current_user(socket, session)

    if socket.assigns.current_user do
      {:cont, socket}
    else
      socket =
        socket
        |> Phoenix.LiveView.put_flash(:error, "Debes iniciar sesión para continuar.")
        |> Phoenix.LiveView.redirect(to: "/iniciar-sesion")

      {:halt, socket}
    end
  end

  def on_mount(:require_admin, _params, session, socket) do
    socket = assign_current_user(socket, session)

    case socket.assigns.current_user do
      %{role: "admin", is_active: true} ->
        # Tracks the current request path in @current_path so the admin
        # sidebar (lib/crc_web/components/layouts.ex, def admin/1) can
        # highlight the active nav link. handle_params runs on mount (both
        # disconnected and connected) and on every subsequent navigation, so
        # this stays accurate without touching any individual admin LiveView.
        socket =
          Phoenix.LiveView.attach_hook(socket, :admin_current_path, :handle_params, fn
            _params, uri, socket ->
              {:cont, Phoenix.Component.assign(socket, :current_path, URI.parse(uri).path)}
          end)

        {:cont, socket}

      _ ->
        socket =
          socket
          |> Phoenix.LiveView.put_flash(:error, "No tienes permiso para acceder a esta sección.")
          |> Phoenix.LiveView.redirect(to: "/")

        {:halt, socket}
    end
  end

  def on_mount(:require_staff, _params, session, socket),
    do: allow_if(socket, session, &staff?/1)

  def on_mount(:require_customer, _params, session, socket),
    do: allow_if(socket, session, &customer?/1)

  def on_mount(:require_profile, _params, session, socket),
    do: allow_if(socket, session, &profile_user?/1)

  def on_mount(:require_lab_access, _params, session, socket) do
    socket = assign_current_user(socket, session)

    if CRC.Lab.can_access?(socket.assigns.current_user) do
      # Same idea as :require_admin — the lab layout highlights the active nav link.
      socket =
        Phoenix.LiveView.attach_hook(socket, :lab_current_path, :handle_params, fn
          _params, uri, socket ->
            {:cont, Phoenix.Component.assign(socket, :current_path, URI.parse(uri).path)}
        end)

      {:cont, socket}
    else
      socket =
        socket
        |> Phoenix.LiveView.put_flash(:error, "No tienes permiso para acceder a esta sección.")
        |> Phoenix.LiveView.redirect(to: "/")

      {:halt, socket}
    end
  end

  # ---------------------------------------------------------------------------
  # Private helpers
  # ---------------------------------------------------------------------------

  defp allow_if(socket, session, allowed?) do
    socket = assign_current_user(socket, session)
    user = socket.assigns.current_user

    if allowed?.(user) do
      {:cont, socket}
    else
      {:halt,
       socket
       |> Phoenix.LiveView.put_flash(:error, "No tienes permiso para acceder a esta sección.")
       |> Phoenix.LiveView.redirect(to: landing_path(user))}
    end
  end

  defp assign_current_user(socket, session) do
    Phoenix.Component.assign_new(socket, :current_user, fn ->
      user_id = session[@session_key]
      user_id && Accounts.get_user(user_id)
    end)
  end

  defp renew_session(conn) do
    delete_csrf_token()

    conn
    |> configure_session(renew: true)
    |> clear_session()
  end
end
