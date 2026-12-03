defmodule CRCWeb.Router do
  use CRCWeb, :router

  import CRCWeb.UserAuth,
    only: [
      fetch_current_user: 2,
      redirect_if_authenticated: 2,
      require_authenticated_user: 2,
      require_admin: 2,
      require_lab_access: 2,
      require_customer: 2,
      require_profile_user: 2,
      require_staff: 2
    ]

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {CRCWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers
    plug :fetch_current_user
    plug :touch_session
  end

  # Pages reached through a secret link: keep them out of search engines and never
  # leak the URL (the token) through the Referer header.
  pipeline :private_link do
    plug :put_private_link_headers
  end

  pipeline :api do
    plug :accepts, ["json"]
  end

  pipeline :require_auth do
    plug :require_authenticated_user
  end

  pipeline :require_admin_role do
    plug :require_admin
  end

  # Café staff tools: active admins and employees only (allowlist; see UserAuth.require_staff/2).
  pipeline :staff_only do
    plug :require_staff
  end

  pipeline :customer_only do
    plug :require_customer
  end

  pipeline :profile_only do
    plug :require_profile_user
  end

  pipeline :require_lab do
    plug :require_lab_access
  end

  # ---------------------------------------------------------------------------
  # Public routes — no authentication required
  # ---------------------------------------------------------------------------

  scope "/", CRCWeb do
    get "/sitemap.xml", SitemapController, :index
  end

  scope "/", CRCWeb do
    pipe_through :browser

    live_session :public,
      on_mount: [{CRCWeb.UserAuth, :fetch_current_user}] do
      live "/", HomeLive
      live "/menu", MenuLive
      live "/colaboraciones", ColaboracionesLive
      live "/confirmar-email", EmailConfirmLive
      # Customer-facing bill page — no login required
      live "/cuenta/:token", CuentaLive
      live "/recuperar-contrasena", ForgotPasswordLive
      live "/recuperar-contrasena/:token", ResetPasswordLive
    end
  end

  # Local stand-in for the photo bucket: only compiled in when the configured storage is the
  # on-disk one (dev/test), never in production. No session/CSRF: every URL is signed.
  if Application.compile_env(:crc, :lab_storage, [])[:adapter] == CRC.Lab.Storage.Local do
    scope "/dev/lab-storage", CRCWeb do
      match :*, "/:token", LabStorageController, :object
    end
  end

  # Customer-facing film lab tracking page and photo gallery — unguessable token, no login
  scope "/", CRCWeb do
    pipe_through [:browser, :private_link]

    live_session :private_link,
      on_mount: [{CRCWeb.UserAuth, :fetch_current_user}] do
      live "/rollo/:token", RolloLive
    end
  end

  # ---------------------------------------------------------------------------
  # Authentication — only accessible without an active session
  # ---------------------------------------------------------------------------

  scope "/", CRCWeb do
    pipe_through [:browser, :redirect_if_authenticated]

    get "/iniciar-sesion", SessionController, :new
    post "/iniciar-sesion", SessionController, :create

    get "/registro", RegistrationController, :new
    post "/registro", RegistrationController, :create
    get "/registro/enviado", RegistrationController, :sent
  end

  # ---------------------------------------------------------------------------
  # Logout — requires active session
  # ---------------------------------------------------------------------------

  scope "/", CRCWeb do
    pipe_through [:browser, :require_auth]

    delete "/cerrar-sesion", SessionController, :delete
  end

  # ---------------------------------------------------------------------------
  # Staff tools — active admins and employees only
  # ---------------------------------------------------------------------------

  scope "/", CRCWeb do
    pipe_through [:browser, :require_auth, :staff_only]

    live_session :staff,
      on_mount: [
        {CRCWeb.UserAuth, :require_authenticated_user},
        {CRCWeb.UserAuth, :require_staff}
      ] do
      live "/bitacora", BitacoraLive
      live "/produccion", ProduccionLive
      live "/faltantes", FaltantesLive
    end
  end

  # ---------------------------------------------------------------------------
  # Employee self-service — active admins and employees only
  # ---------------------------------------------------------------------------

  scope "/", CRCWeb.Employee, as: :employee do
    pipe_through [:browser, :require_auth, :staff_only]

    live_session :employee,
      on_mount: [
        {CRCWeb.UserAuth, :require_authenticated_user},
        {CRCWeb.UserAuth, :require_staff}
      ] do
      live "/mi-horario", MyScheduleLive
      live "/calendario", CalendarioLive
    end
  end

  # Own profile — admins, employees and the lab owner (customers get /mi-cuenta).
  scope "/", CRCWeb.Employee, as: :employee do
    pipe_through [:browser, :require_auth, :profile_only]

    live_session :profile,
      on_mount: [
        {CRCWeb.UserAuth, :require_authenticated_user},
        {CRCWeb.UserAuth, :require_profile}
      ] do
      live "/mi-perfil", ProfileLive
    end
  end

  # ---------------------------------------------------------------------------
  # Customer area — active customer accounts only
  # ---------------------------------------------------------------------------

  scope "/", CRCWeb.Customer, as: :customer do
    pipe_through [:browser, :require_auth, :customer_only]

    live_session :customer,
      on_mount: [
        {CRCWeb.UserAuth, :require_authenticated_user},
        {CRCWeb.UserAuth, :require_customer}
      ] do
      live "/mi-cuenta", AccountLive
    end
  end

  # ---------------------------------------------------------------------------
  # Admin panel — requires admin role
  # ---------------------------------------------------------------------------

  scope "/admin", CRCWeb.Admin, as: :admin do
    pipe_through [:browser, :require_auth, :require_admin_role]

    live_session :admin,
      on_mount: [{CRCWeb.UserAuth, :require_admin}],
      layout: {CRCWeb.Layouts, :admin} do
      live "/", DashboardLive
      live "/usuarios", UsersLive
      live "/clientes", ClientesLive
      live "/clientes/:id", ClienteLive
      live "/lealtad", LealtadLive
      live "/platillos", PlatillosLive
      live "/platillos/categorias", CategoriesLive
      live "/paquetes", PackagesLive
      live "/proveedores", SuppliersLive
      live "/insumos", ProductsLive
      live "/insumos/categorias", ProductCategoriesLive
      live "/insumos/merma", MermaLive
      live "/inventario", InventarioLive
      live "/eventos", EventsLive
      live "/colaboradores", CollaboratorsLive
      live "/eventos/tipos", EventTypesLive
      live "/ventas", VentasLive
      live "/ventas/manual", VentaManualLive
      live "/rendimiento", RendimientoLive
      live "/finanzas", FinanzasLive
      live "/mesas", MesasLive
      live "/descuentos", DescuentosLive
      live "/horarios", HorariosLive
      live "/asistencia", AsistenciaLive
      live "/calendario", CalendarioLive
      live "/cumpleanos", CumpleanosLive
      live "/configuracion", ConfiguracionLive
      live "/produccion", ProduccionLive
    end

    # Plain controller routes — not LiveViews, so they live outside
    # live_session :admin, but share the same auth pipeline.
    get "/reportes/finanzas.csv", ReportController, :finanzas_csv
    get "/reportes/desperdicio.csv", ReportController, :desperdicio_csv
    get "/reportes/ventas.csv", ReportController, :ventas_csv
  end

  # ---------------------------------------------------------------------------
  # La Vera Film House — lab owner (role "lab"), staff and admins; active users only
  # ---------------------------------------------------------------------------

  scope "/laboratorio", CRCWeb.Lab, as: :lab do
    pipe_through [:browser, :require_auth, :require_lab]

    live_session :lab,
      on_mount: [{CRCWeb.UserAuth, :require_lab_access}],
      layout: {CRCWeb.Layouts, :lab} do
      live "/", BoardLive
      live "/nuevo", NewLive
      live "/servicios", ServicesLive
      live "/solicitudes", RequestsLive
      live "/:id", ShowLive
    end
  end

  # ---------------------------------------------------------------------------
  # Stations — requires active session
  # ---------------------------------------------------------------------------

  scope "/mesa", CRCWeb.Waiter, as: :waiter do
    pipe_through [:browser, :require_auth, :staff_only]

    live_session :waiter,
      on_mount: [
        {CRCWeb.UserAuth, :require_authenticated_user},
        {CRCWeb.UserAuth, :require_staff}
      ] do
      live "/", TableLive
      live "/historial", HistorialLive
      live "/:id", OrderLive
    end
  end

  scope "/cocina", CRCWeb.Kitchen, as: :kitchen do
    pipe_through [:browser, :require_auth, :staff_only]

    live_session :kitchen,
      on_mount: [
        {CRCWeb.UserAuth, :require_authenticated_user},
        {CRCWeb.UserAuth, :require_staff}
      ] do
      live "/", DisplayLive
    end
  end

  scope "/barra", CRCWeb.Barra, as: :barra do
    pipe_through [:browser, :require_auth, :staff_only]

    live_session :barra,
      on_mount: [
        {CRCWeb.UserAuth, :require_authenticated_user},
        {CRCWeb.UserAuth, :require_staff}
      ] do
      live "/", DisplayLive
    end
  end

  # ---------------------------------------------------------------------------
  # Development tools
  # ---------------------------------------------------------------------------

  if Application.compile_env(:crc, :dev_routes) do
    import Phoenix.LiveDashboard.Router

    scope "/dev" do
      pipe_through :browser

      live_dashboard "/dashboard", metrics: CRCWeb.Telemetry
      forward "/mailbox", Plug.Swoosh.MailboxPreview
    end
  end

  # ---------------------------------------------------------------------------
  # Rolling session — touch the cookie on every request so the 8-hour
  # inactivity timer resets whenever the user opens the app.
  # ---------------------------------------------------------------------------

  defp put_private_link_headers(conn, _opts) do
    conn
    |> put_resp_header("x-robots-tag", "noindex, nofollow")
    |> put_resp_header("referrer-policy", "no-referrer")
    |> put_resp_header("cache-control", "private, no-store")
  end

  defp touch_session(conn, _opts) do
    if get_session(conn, "user_id") do
      put_session(conn, "_active_at", System.system_time(:second))
    else
      conn
    end
  end
end
