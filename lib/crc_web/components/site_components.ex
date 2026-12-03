defmodule CRCWeb.Components.SiteComponents do
  @moduledoc "Shared site-wide UI components: navbar, footer, and menu item card."

  use Phoenix.Component

  import CRCWeb.CoreComponents, only: [icon: 1]
  alias Phoenix.LiveView.JS

  use Phoenix.VerifiedRoutes,
    endpoint: CRCWeb.Endpoint,
    router: CRCWeb.Router,
    statics: CRCWeb.static_paths()

  # ---------------------------------------------------------------------------
  # Navbar component
  # ---------------------------------------------------------------------------

  attr :nav_open, :boolean, default: false
  # :home | :menu | :colaboraciones (colaboraciones page keeps its atom as-is)
  attr :current_page, :atom, default: :home
  attr :current_user, :map, default: nil

  def site_navbar(assigns) do
    ~H"""
    <%!-- contents wrapper lets us have nav + mobile overlay as sibling elements --%>
    <div class="contents">
      <nav class="fixed top-0 left-0 right-0 z-50 bg-base-100/95 backdrop-blur-sm border-b border-base-300 shadow-sm">
        <div class="max-w-7xl mx-auto px-4 sm:px-6 lg:px-8">
          <div class="flex items-center justify-between h-16 gap-4">
            <%!-- Logo --%>
            <a
              href="/"
              class="flex items-center shrink-0 group"
              aria-label="Café Raíces y Cultura — Inicio"
            >
              <img
                src="/images/brand/logo-color.webp"
                alt="Café Raíces y Cultura"
                class="h-11 w-auto transition-opacity group-hover:opacity-80"
              />
            </a>

            <%!-- Desktop links (public) --%>
            <div class="hidden md:flex items-center gap-5 flex-1">
              <a
                href={if @current_page == :home, do: "#nosotros", else: "/#nosotros"}
                class="text-sm font-medium text-base-content/70 hover:text-primary transition-colors whitespace-nowrap"
              >
                Nosotros
              </a>
              <a
                href={~p"/menu"}
                class={"text-sm font-medium transition-colors whitespace-nowrap #{if @current_page == :menu, do: "text-primary font-semibold", else: "text-base-content/70 hover:text-primary"}"}
              >
                Menú
              </a>
              <a
                href={vera_path(@current_user)}
                class="text-sm font-medium text-base-content/70 hover:text-primary transition-colors whitespace-nowrap"
              >
                La Vera Film House
              </a>
              <a
                href={~p"/colaboraciones"}
                class={"btn btn-sm whitespace-nowrap #{if @current_page == :colaboraciones, do: "btn-neutral", else: "btn-primary"}"}
              >
                Colabora
              </a>
            </div>

            <%!-- Right side: staff links dropdown + hamburger --%>
            <div class="flex items-center gap-2 shrink-0">
              <%!-- Desktop: staff dropdown (visible md+) --%>
              <%= if @current_user do %>
                <div class="hidden md:block">
                  <div class="dropdown dropdown-end">
                    <button
                      tabindex="0"
                      class="flex items-center gap-2 px-2.5 py-1.5 rounded-lg bg-base-200 border border-base-300 hover:bg-base-300 transition-colors cursor-pointer"
                    >
                      <div class="size-6 rounded-full bg-primary flex items-center justify-center text-primary-content text-xs font-bold shrink-0 overflow-hidden">
                        <%= if @current_user.avatar_url do %>
                          <img
                            src={@current_user.avatar_url}
                            alt={@current_user.name}
                            class="size-6 object-cover"
                          />
                        <% else %>
                          {String.first(@current_user.name) |> String.upcase()}
                        <% end %>
                      </div>
                      <span class="text-xs font-medium text-base-content/80 max-w-[100px] truncate hidden lg:block">
                        {@current_user.name}
                      </span>
                      <%= if @current_user.stations != [] do %>
                        <span class="badge badge-xs badge-ghost hidden lg:inline-flex">
                          {Enum.join(@current_user.stations, " · ")}
                        </span>
                      <% end %>
                      <svg
                        xmlns="http://www.w3.org/2000/svg"
                        class="size-3 text-base-content/65"
                        fill="none"
                        viewBox="0 0 24 24"
                        stroke="currentColor"
                      >
                        <path
                          stroke-linecap="round"
                          stroke-linejoin="round"
                          stroke-width="2"
                          d="M19 9l-7 7-7-7"
                        />
                      </svg>
                    </button>
                    <ul
                      tabindex="0"
                      class="dropdown-content z-50 menu menu-sm bg-base-100 rounded-2xl shadow-xl border border-base-300 w-52 mt-2 p-2 space-y-0.5"
                    >
                      <%!-- User info header --%>
                      <li class="px-3 py-2 border-b border-base-200 mb-1 pointer-events-none">
                        <p class="text-sm font-semibold text-base-content">{@current_user.name}</p>
                        <p class="text-xs text-base-content/70">
                          {role_name(@current_user.role)}
                          {if @current_user.stations != [],
                            do: " · #{Enum.join(@current_user.stations, " · ")}",
                            else: ""}
                        </p>
                      </li>
                      <%!-- Common staff links --%>
                      <li>
                        <a
                          href={profile_path(@current_user)}
                          class="flex items-center gap-2 rounded-lg px-3 py-2 text-sm hover:bg-base-200"
                        >
                          <.icon name="hero-user-circle" class="size-4 text-base-content/70" />
                          {profile_label(@current_user)}
                        </a>
                      </li>
                      <%!-- Staff only (admin, empleado): customers and the lab owner get their own area --%>
                      <%= if @current_user.role in ~w(admin empleado) do %>
                        <li>
                          <a
                            href="/bitacora"
                            class="flex items-center gap-2 rounded-lg px-3 py-2 text-sm hover:bg-base-200"
                          >
                            <.icon
                              name="hero-clipboard-document-check"
                              class="size-4 text-base-content/70"
                            /> Bitácora de Turno
                          </a>
                        </li>
                        <li>
                          <a
                            href="/produccion"
                            class="flex items-center gap-2 rounded-lg px-3 py-2 text-sm hover:bg-base-200"
                          >
                            <.icon name="hero-beaker" class="size-4 text-base-content/70" />
                            Producción
                          </a>
                        </li>
                        <li>
                          <a
                            href="/faltantes"
                            class="flex items-center gap-2 rounded-lg px-3 py-2 text-sm font-semibold bg-warning/10 text-warning hover:bg-warning/20"
                          >
                            <.icon name="hero-shopping-cart" class="size-4" /> Faltantes
                          </a>
                        </li>
                        <%!-- Calendario para empleados (no admin) --%>
                        <%= if @current_user.role != "admin" do %>
                          <li>
                            <a
                              href="/calendario"
                              class="flex items-center gap-2 rounded-lg px-3 py-2 text-sm hover:bg-base-200"
                            >
                              <.icon name="hero-table-cells" class="size-4 text-base-content/70" />
                              Calendario
                            </a>
                          </li>
                        <% end %>
                      <% end %>
                      <%!-- Admin links --%>
                      <%= if @current_user.role == "admin" do %>
                        <li>
                          <a
                            href="/admin"
                            class="flex items-center gap-2 rounded-lg px-3 py-2 text-sm hover:bg-base-200"
                          >
                            <.icon name="hero-squares-2x2" class="size-4 text-base-content/70" />
                            Panel
                          </a>
                        </li>
                        <li>
                          <a
                            href="/mi-horario"
                            class="flex items-center gap-2 rounded-lg px-3 py-2 text-sm hover:bg-base-200"
                          >
                            <.icon name="hero-calendar-days" class="size-4 text-base-content/70" />
                            Mi horario
                          </a>
                        </li>
                        <li>
                          <a
                            href="/mesa"
                            class="flex items-center gap-2 rounded-lg px-3 py-2 text-sm hover:bg-base-200"
                          >
                            <.icon
                              name="hero-clipboard-document-list"
                              class="size-4 text-base-content/70"
                            /> Comandas
                          </a>
                        </li>
                        <li>
                          <a
                            href="/mesa/historial"
                            class="flex items-center gap-2 rounded-lg px-3 py-2 text-sm hover:bg-base-200"
                          >
                            <.icon name="hero-clock" class="size-4 text-base-content/70" /> Historial
                          </a>
                        </li>
                        <li>
                          <a
                            href="/cocina"
                            class="flex items-center gap-2 rounded-lg px-3 py-2 text-sm hover:bg-base-200"
                          >
                            <.icon name="hero-fire" class="size-4 text-base-content/70" /> Cocina
                          </a>
                        </li>
                        <li>
                          <a
                            href="/barra"
                            class="flex items-center gap-2 rounded-lg px-3 py-2 text-sm hover:bg-base-200"
                          >
                            <.icon name="hero-beaker" class="size-4 text-base-content/70" /> Barra
                          </a>
                        </li>
                      <% end %>
                      <%!-- Empleado links --%>
                      <%= if @current_user.role == "empleado" do %>
                        <li>
                          <a
                            href="/mi-horario"
                            class="flex items-center gap-2 rounded-lg px-3 py-2 text-sm hover:bg-base-200"
                          >
                            <.icon name="hero-calendar-days" class="size-4 text-base-content/70" />
                            Mi horario
                          </a>
                        </li>
                        <%= if "sala" in @current_user.stations do %>
                          <li>
                            <a
                              href="/mesa"
                              class="flex items-center gap-2 rounded-lg px-3 py-2 text-sm hover:bg-base-200"
                            >
                              <.icon
                                name="hero-clipboard-document-list"
                                class="size-4 text-base-content/70"
                              /> Comandas
                            </a>
                          </li>
                          <li>
                            <a
                              href="/mesa/historial"
                              class="flex items-center gap-2 rounded-lg px-3 py-2 text-sm hover:bg-base-200"
                            >
                              <.icon name="hero-clock" class="size-4 text-base-content/70" />
                              Historial
                            </a>
                          </li>
                        <% end %>
                        <%= if "cocina" in @current_user.stations do %>
                          <li>
                            <a
                              href="/cocina"
                              class="flex items-center gap-2 rounded-lg px-3 py-2 text-sm hover:bg-base-200"
                            >
                              <.icon name="hero-fire" class="size-4 text-base-content/70" /> Cocina
                            </a>
                          </li>
                        <% end %>
                        <%= if "barra" in @current_user.stations do %>
                          <li>
                            <a
                              href="/barra"
                              class="flex items-center gap-2 rounded-lg px-3 py-2 text-sm hover:bg-base-200"
                            >
                              <.icon name="hero-beaker" class="size-4 text-base-content/70" /> Barra
                            </a>
                          </li>
                        <% end %>
                      <% end %>
                      <%!-- Divider + logout --%>
                      <li class="border-t border-base-200 mt-1 pt-1">
                        <form action="/cerrar-sesion" method="post">
                          <input type="hidden" name="_method" value="delete" />
                          <input
                            type="hidden"
                            name="_csrf_token"
                            value={Phoenix.Controller.get_csrf_token()}
                          />
                          <button
                            type="submit"
                            class="flex items-center gap-2 w-full rounded-lg px-3 py-2 text-sm text-error hover:bg-error/10 transition-colors"
                          >
                            <.icon name="hero-arrow-right-on-rectangle" class="size-4" />
                            Cerrar sesión
                          </button>
                        </form>
                      </li>
                    </ul>
                  </div>
                </div>
              <% else %>
                <a
                  href="/iniciar-sesion"
                  class="hidden md:inline-flex btn btn-sm btn-ghost text-base-content/70 hover:text-base-content"
                >
                  Iniciar sesión
                </a>
              <% end %>

              <%!-- Hamburger (mobile only) --%>
              <button
                phx-click="toggle_nav"
                class="md:hidden btn btn-ghost btn-sm p-1"
                aria-label="Abrir menú"
              >
                <svg
                  :if={!@nav_open}
                  xmlns="http://www.w3.org/2000/svg"
                  class="h-6 w-6"
                  fill="none"
                  viewBox="0 0 24 24"
                  stroke="currentColor"
                >
                  <path
                    stroke-linecap="round"
                    stroke-linejoin="round"
                    stroke-width="2"
                    d="M4 6h16M4 12h16M4 18h16"
                  />
                </svg>
                <svg
                  :if={@nav_open}
                  xmlns="http://www.w3.org/2000/svg"
                  class="h-6 w-6"
                  fill="none"
                  viewBox="0 0 24 24"
                  stroke="currentColor"
                >
                  <path
                    stroke-linecap="round"
                    stroke-linejoin="round"
                    stroke-width="2"
                    d="M6 18L18 6M6 6l12 12"
                  />
                </svg>
              </button>
            </div>
          </div>
        </div>
      </nav>

      <%!-- Mobile nav overlay — rendered OUTSIDE <nav> so it is a true fixed fullscreen panel.
         backdrop (z-40) blocks page interactions; panel (z-50) scrolls independently. --%>
      <%= if @nav_open do %>
        <%!-- Backdrop: invisible, captures taps outside the panel to close the menu --%>
        <div
          class="fixed inset-0 z-40 md:hidden"
          phx-click="close_nav"
          aria-hidden="true"
        >
        </div>

        <%!-- Scrollable panel: starts right below the navbar (top-16 = 64px) --%>
        <div class="fixed inset-x-0 top-16 bottom-0 z-50 md:hidden bg-base-100 border-t border-base-300 overflow-y-auto overscroll-contain shadow-lg">
          <div class="px-4 py-3 space-y-1 pb-10">
            <%!-- Public links --%>
            <a
              href={if @current_page == :home, do: "#nosotros", else: "/#nosotros"}
              phx-click="close_nav"
              class="flex items-center gap-3 py-2.5 px-2 text-base font-medium text-base-content/80 hover:text-primary rounded-lg hover:bg-base-200 transition-colors"
            >
              Nosotros
            </a>
            <a
              href={~p"/menu"}
              phx-click="close_nav"
              class="flex items-center gap-3 py-2.5 px-2 text-base font-medium text-base-content/80 hover:text-primary rounded-lg hover:bg-base-200 transition-colors"
            >
              Menú
            </a>
            <a
              href={vera_path(@current_user)}
              phx-click="close_nav"
              class="flex items-center gap-3 py-2.5 px-2 text-base font-medium text-base-content/80 hover:text-primary rounded-lg hover:bg-base-200 transition-colors"
            >
              La Vera Film House
            </a>
            <a
              href={~p"/colaboraciones"}
              phx-click="close_nav"
              class="flex items-center gap-3 py-2.5 px-2 text-base font-medium text-base-content/80 hover:text-primary rounded-lg hover:bg-base-200 transition-colors"
            >
              Colaboraciones
            </a>

            <%= if @current_user do %>
              <%!-- User identity --%>
              <div class="flex items-center gap-3 py-3 px-2 mt-2 border-t border-base-300">
                <div class="size-9 rounded-full bg-primary flex items-center justify-center text-primary-content text-sm font-bold shrink-0 overflow-hidden">
                  <%= if @current_user.avatar_url do %>
                    <img
                      src={@current_user.avatar_url}
                      alt={@current_user.name}
                      class="size-9 object-cover"
                    />
                  <% else %>
                    {String.first(@current_user.name) |> String.upcase()}
                  <% end %>
                </div>
                <div class="min-w-0">
                  <p class="text-sm font-semibold text-base-content truncate">{@current_user.name}</p>
                  <p class="text-xs text-base-content/70">
                    {role_name(@current_user.role)}
                    {if @current_user.stations != [],
                      do: " · #{Enum.join(@current_user.stations, " · ")}",
                      else: ""}
                  </p>
                </div>
              </div>

              <%!-- Staff links --%>
              <div class="space-y-1 pb-1">
                <a
                  href={profile_path(@current_user)}
                  phx-click="close_nav"
                  class="flex items-center gap-3 py-2.5 px-2 text-sm font-medium text-base-content rounded-lg hover:bg-base-200 transition-colors"
                >
                  <.icon name="hero-user-circle" class="size-5 text-primary" /> {profile_label(
                    @current_user
                  )}
                </a>
                <%= if @current_user.role in ~w(admin empleado) do %>
                  <a
                    href="/bitacora"
                    phx-click="close_nav"
                    class="flex items-center gap-3 py-2.5 px-2 text-sm font-medium text-base-content rounded-lg hover:bg-base-200 transition-colors"
                  >
                    <.icon name="hero-clipboard-document-check" class="size-5 text-primary" />
                    Bitácora de Turno
                  </a>
                  <a
                    href="/produccion"
                    phx-click="close_nav"
                    class="flex items-center gap-3 py-2.5 px-2 text-sm font-medium text-base-content rounded-lg hover:bg-base-200 transition-colors"
                  >
                    <.icon name="hero-beaker" class="size-5 text-primary" /> Producción
                  </a>
                  <a
                    href="/faltantes"
                    phx-click="close_nav"
                    class="flex items-center gap-3 py-2.5 px-2 text-sm font-semibold text-warning bg-warning/10 rounded-lg hover:bg-warning/20 transition-colors"
                  >
                    <.icon name="hero-shopping-cart" class="size-5" /> Faltantes
                  </a>
                  <%!-- Calendario para empleados (no admin) --%>
                  <%= if @current_user.role != "admin" do %>
                    <a
                      href="/calendario"
                      phx-click="close_nav"
                      class="flex items-center gap-3 py-2.5 px-2 text-sm font-medium text-base-content rounded-lg hover:bg-base-200 transition-colors"
                    >
                      <.icon name="hero-table-cells" class="size-5 text-primary" />
                      Calendario de actividades
                    </a>
                  <% end %>
                <% end %>
                <%= if @current_user.role == "admin" do %>
                  <a
                    href="/admin"
                    phx-click="close_nav"
                    class="flex items-center gap-3 py-2.5 px-2 text-sm font-medium text-base-content rounded-lg hover:bg-base-200 transition-colors"
                  >
                    <.icon name="hero-squares-2x2" class="size-5 text-primary" />
                    Panel de administración
                  </a>
                  <a
                    href="/mi-horario"
                    phx-click="close_nav"
                    class="flex items-center gap-3 py-2.5 px-2 text-sm font-medium text-base-content rounded-lg hover:bg-base-200 transition-colors"
                  >
                    <.icon name="hero-calendar-days" class="size-5 text-primary" /> Mi horario
                  </a>
                  <a
                    href="/mesa"
                    phx-click="close_nav"
                    class="flex items-center gap-3 py-2.5 px-2 text-sm font-medium text-base-content rounded-lg hover:bg-base-200 transition-colors"
                  >
                    <.icon name="hero-clipboard-document-list" class="size-5 text-primary" /> Comandas
                  </a>
                  <a
                    href="/mesa/historial"
                    phx-click="close_nav"
                    class="flex items-center gap-3 py-2.5 px-2 text-sm font-medium text-base-content rounded-lg hover:bg-base-200 transition-colors"
                  >
                    <.icon name="hero-clock" class="size-5 text-primary" /> Historial de comandas
                  </a>
                  <a
                    href="/cocina"
                    phx-click="close_nav"
                    class="flex items-center gap-3 py-2.5 px-2 text-sm font-medium text-base-content rounded-lg hover:bg-base-200 transition-colors"
                  >
                    <.icon name="hero-fire" class="size-5 text-primary" /> Cocina
                  </a>
                  <a
                    href="/barra"
                    phx-click="close_nav"
                    class="flex items-center gap-3 py-2.5 px-2 text-sm font-medium text-base-content rounded-lg hover:bg-base-200 transition-colors"
                  >
                    <.icon name="hero-beaker" class="size-5 text-primary" /> Barra
                  </a>
                <% end %>
                <%= if @current_user.role == "empleado" do %>
                  <a
                    href="/mi-horario"
                    phx-click="close_nav"
                    class="flex items-center gap-3 py-2.5 px-2 text-sm font-medium text-base-content rounded-lg hover:bg-base-200 transition-colors"
                  >
                    <.icon name="hero-calendar-days" class="size-5 text-primary" /> Mi horario
                  </a>
                  <%= if "sala" in @current_user.stations do %>
                    <a
                      href="/mesa"
                      phx-click="close_nav"
                      class="flex items-center gap-3 py-2.5 px-2 text-sm font-medium text-base-content rounded-lg hover:bg-base-200 transition-colors"
                    >
                      <.icon name="hero-clipboard-document-list" class="size-5 text-primary" />
                      Comandas
                    </a>
                    <a
                      href="/mesa/historial"
                      phx-click="close_nav"
                      class="flex items-center gap-3 py-2.5 px-2 text-sm font-medium text-base-content rounded-lg hover:bg-base-200 transition-colors"
                    >
                      <.icon name="hero-clock" class="size-5 text-primary" /> Historial
                    </a>
                  <% end %>
                  <%= if "cocina" in @current_user.stations do %>
                    <a
                      href="/cocina"
                      phx-click="close_nav"
                      class="flex items-center gap-3 py-2.5 px-2 text-sm font-medium text-base-content rounded-lg hover:bg-base-200 transition-colors"
                    >
                      <.icon name="hero-fire" class="size-5 text-primary" /> Cocina
                    </a>
                  <% end %>
                  <%= if "barra" in @current_user.stations do %>
                    <a
                      href="/barra"
                      phx-click="close_nav"
                      class="flex items-center gap-3 py-2.5 px-2 text-sm font-medium text-base-content rounded-lg hover:bg-base-200 transition-colors"
                    >
                      <.icon name="hero-beaker" class="size-5 text-primary" /> Barra
                    </a>
                  <% end %>
                <% end %>
              </div>

              <%!-- Logout --%>
              <div class="border-t border-base-300 pt-2">
                <form action="/cerrar-sesion" method="post">
                  <input type="hidden" name="_method" value="delete" />
                  <input
                    type="hidden"
                    name="_csrf_token"
                    value={Phoenix.Controller.get_csrf_token()}
                  />
                  <button
                    type="submit"
                    class="flex items-center gap-3 w-full py-2.5 px-2 text-sm font-medium text-error rounded-lg hover:bg-error/10 transition-colors"
                  >
                    <.icon name="hero-arrow-right-on-rectangle" class="size-5" /> Cerrar sesión
                  </button>
                </form>
              </div>
            <% else %>
              <div class="border-t border-base-300 pt-2">
                <a
                  href="/iniciar-sesion"
                  phx-click="close_nav"
                  class="flex items-center justify-center py-2.5 px-2 text-sm text-base-content/70 hover:text-base-content rounded-lg hover:bg-base-200 transition-colors"
                >
                  Iniciar sesión
                </a>
              </div>
            <% end %>
          </div>
        </div>
      <% end %>
    </div>
    """
  end

  # ---------------------------------------------------------------------------
  # Footer component
  # ---------------------------------------------------------------------------

  def site_footer(assigns) do
    ~H"""
    <footer class="bg-neutral text-neutral-content py-8 sm:py-10">
      <div class="max-w-7xl mx-auto px-4 sm:px-6 lg:px-8">
        <div class="flex flex-col sm:flex-row items-center justify-between gap-4">
          <a href="/" aria-label="Café Raíces y Cultura — Inicio">
            <img
              src="/images/brand/logo-white.webp"
              alt="Café Raíces y Cultura"
              class="h-12 w-auto opacity-90 hover:opacity-100 transition-opacity"
            />
          </a>

          <nav class="flex gap-5 text-sm text-neutral-content/70">
            <a href="/#nosotros" class="hover:text-neutral-content transition-colors">Nosotros</a>
            <a href={~p"/menu"} class="hover:text-neutral-content transition-colors">Menú</a>
            <a href={~p"/colaboraciones"} class="hover:text-neutral-content transition-colors">
              Colaboraciones
            </a>
            <a href="/#contacto" class="hover:text-neutral-content transition-colors">Contacto</a>
          </nav>

          <div class="flex items-center gap-4">
            <p class="text-xs text-neutral-content/75">
              © {Date.utc_today().year} Café Raíces y Cultura
            </p>
            <a
              href="/iniciar-sesion"
              class="text-xs text-neutral-content/75 hover:text-neutral-content transition-colors"
            >
              Iniciar sesión o crear cuenta
            </a>
          </div>
        </div>

        <div class="mt-6 pt-5 border-t border-neutral-content/10 text-center">
          <p class="text-xs text-neutral-content/75">
            Desarrollado y soportado por{" "}
            <a
              href="https://livecraft.com.mx/"
              target="_blank"
              rel="noopener noreferrer"
              class="hover:text-neutral-content transition-colors underline underline-offset-2"
            >
              LiveCraft
            </a>
          </p>
        </div>
      </div>
    </footer>
    """
  end

  # ---------------------------------------------------------------------------
  # Menu item card
  # ---------------------------------------------------------------------------

  attr :item, :map, required: true

  def menu_item_card(assigns) do
    desc = Map.get(assigns.item, :description)
    has_desc = is_binary(desc) && String.trim(desc) != ""
    image_url = Map.get(assigns.item, :image_url)
    has_image = is_binary(image_url) && image_url != ""

    assigns =
      assigns
      |> assign(:desc, desc)
      |> assign(:has_desc, has_desc)
      |> assign(:image_url, image_url)
      |> assign(:has_image, has_image)
      |> assign(:modal_id, "item-detail-#{assigns.item.id}")

    ~H"""
    <button
      type="button"
      id={"menu-item-#{@item.id}"}
      phx-click={
        JS.show(to: "##{@modal_id}", display: "flex")
        |> JS.add_class("overflow-hidden", to: "body")
      }
      class="group text-left w-full h-full bg-base-100 border border-base-300 rounded-2xl overflow-hidden shadow-sm hover:shadow-md hover:border-primary/40 transition-all flex flex-col focus:outline-none focus-visible:ring-2 focus-visible:ring-primary/50"
    >
      <%!-- Image slot — always present so every card is the same height --%>
      <div class="relative aspect-[4/3] bg-base-200 shrink-0 overflow-hidden">
        <%= if @has_image do %>
          <img
            src={@image_url}
            alt={@item.name}
            loading="lazy"
            class="absolute inset-0 w-full h-full object-cover"
          />
        <% else %>
          <span class="absolute inset-0 flex items-center justify-center">
            <img
              src="/images/brand/logo-color.webp"
              alt=""
              class="h-10 sm:h-12 w-auto opacity-15"
            />
          </span>
        <% end %>
        <span class="absolute top-2 right-2 bg-primary text-primary-content text-xs sm:text-sm font-bold px-2.5 py-1 rounded-full shadow-sm">
          ${format_price(@item.price)}
        </span>
        <span
          :if={Map.get(@item, :featured)}
          class="absolute top-2 left-2 bg-accent text-accent-content text-[11px] font-semibold px-2 py-0.5 rounded-full shadow-sm"
        >
          Recomendado
        </span>
      </div>

      <div class="p-3 sm:p-4 flex-1 flex flex-col gap-1">
        <h3 class="text-sm sm:text-base font-bold text-base-content leading-snug group-hover:text-primary transition-colors">
          {@item.name}
        </h3>
        <span class="inline-flex items-center gap-1 text-xs text-base-content/65 group-hover:text-primary/70 transition-colors">
          Ver detalle <.icon name="hero-chevron-right" class="size-3" />
        </span>
      </div>
    </button>

    <%!-- ── Detail modal ── --%>
    <div
      role="dialog"
      aria-modal="true"
      id={@modal_id}
      class="hidden fixed inset-0 z-50 items-center justify-center p-4"
      phx-window-keydown={
        JS.hide(to: "##{@modal_id}") |> JS.remove_class("overflow-hidden", to: "body")
      }
      phx-key="Escape"
    >
      <div
        class="absolute inset-0 bg-black/60 backdrop-blur-sm"
        phx-click={JS.hide(to: "##{@modal_id}") |> JS.remove_class("overflow-hidden", to: "body")}
      >
      </div>

      <div class="relative z-10 w-full max-w-sm bg-base-100 rounded-2xl shadow-2xl overflow-hidden mx-auto max-h-[85vh] flex flex-col">
        <div class="relative aspect-[16/9] bg-base-200 shrink-0 overflow-hidden">
          <%= if @has_image do %>
            <img
              src={@image_url}
              alt={@item.name}
              class="absolute inset-0 w-full h-full object-cover"
            />
          <% else %>
            <span class="absolute inset-0 flex items-center justify-center">
              <img src="/images/brand/logo-color.webp" alt="" class="h-14 w-auto opacity-15" />
            </span>
          <% end %>
          <button
            type="button"
            class="absolute top-2 right-2 btn btn-sm btn-circle bg-base-100/90 border-0 hover:bg-base-100"
            phx-click={JS.hide(to: "##{@modal_id}") |> JS.remove_class("overflow-hidden", to: "body")}
            aria-label="Cerrar"
          >
            <.icon name="hero-x-mark" class="size-4" />
          </button>
        </div>

        <div class="p-5 space-y-3 overflow-y-auto">
          <div class="flex items-start justify-between gap-3">
            <h3 class="text-lg font-bold text-base-content leading-snug">{@item.name}</h3>
            <span class="text-xl font-bold text-primary whitespace-nowrap shrink-0">
              ${format_price(@item.price)}
            </span>
          </div>
          <p
            :if={@has_desc}
            class="text-sm text-base-content/70 leading-relaxed whitespace-pre-line"
          >
            {@desc}
          </p>
          <div :if={Map.get(@item, :featured)}>
            <span class="inline-block bg-accent/20 text-accent-content border border-accent/40 text-xs font-semibold px-3 py-1 rounded-full">
              Recomendado
            </span>
          </div>
        </div>
      </div>
    </div>
    """
  end

  # ---------------------------------------------------------------------------
  # Private helpers
  # ---------------------------------------------------------------------------

  # "La Vera Film House" is a public menu entry; where it leads depends on who is looking.
  defp vera_path(nil), do: "/registro"
  defp vera_path(%{role: "cliente"}), do: "/mi-cuenta"
  defp vera_path(user), do: if(CRC.Lab.can_access?(user), do: "/laboratorio", else: "/")

  # Customers have their own area; everyone else uses the staff profile page.
  defp profile_path(%{role: "cliente"}), do: "/mi-cuenta"
  defp profile_path(_), do: "/mi-perfil"

  defp profile_label(%{role: "cliente"}), do: "Mi cuenta"
  defp profile_label(_), do: "Mi Perfil"

  defp role_name("admin"), do: "Administrador"
  defp role_name("lab"), do: "Administrador de laboratorio"
  defp role_name("cliente"), do: "Cliente"
  defp role_name(_), do: "Empleado"

  defp format_price(%Decimal{} = price) do
    price |> Decimal.round(0) |> Decimal.to_string()
  end

  defp format_price(price), do: "#{price}"

  # ---------------------------------------------------------------------------
  # Contextual help banner
  # ---------------------------------------------------------------------------

  @doc """
  Renders a collapsible info banner explaining the purpose of a form or page.

  ## Attributes
    - `title`   — Short headline, e.g. "¿Para qué sirve este formulario?"
    - `inner_block` — Content (text, lists, etc.) rendered inside the banner.

  ## Example
      <SiteComponents.help_banner title="¿Cómo funciona el precio neto?">
        <p>El <strong>precio neto</strong> es el costo real de adquisición por unidad...</p>
      </SiteComponents.help_banner>
  """
  attr :title, :string, default: "¿Cómo funciona esto?"
  slot :inner_block, required: true

  def help_banner(assigns) do
    ~H"""
    <details class="group rounded-xl border border-info/30 bg-info/5 text-sm mb-4">
      <summary class="flex cursor-pointer items-center gap-2 px-4 py-3 font-medium text-info list-none select-none">
        <.icon name="hero-information-circle" class="size-4 shrink-0" />
        <span class="flex-1">{@title}</span>
        <.icon
          name="hero-chevron-down"
          class="size-4 shrink-0 transition-transform group-open:rotate-180"
        />
      </summary>
      <div class="px-4 pb-4 text-base-content/70 space-y-1.5 text-xs leading-relaxed">
        {render_slot(@inner_block)}
      </div>
    </details>
    """
  end

  @doc """
  Queue position badge for the kitchen and barra screens: 1 is the comanda
  that has waited longest. Positions shift as orders finish, so the rule for
  staff is always "start with the 1" (or the first one nobody has taken).
  """
  attr :n, :integer, required: true

  def queue_number(assigns) do
    ~H"""
    <span
      class={[
        "shrink-0 size-9 rounded-xl flex items-center justify-center text-lg font-black tabular-nums",
        if(@n == 1,
          do: "bg-primary text-primary-content",
          else: "bg-base-content/10 text-base-content"
        )
      ]}
      title={"Turno #{@n}"}
    >
      {@n}
    </span>
    """
  end

  # ---------------------------------------------------------------------------
  # Photo lightbox
  # ---------------------------------------------------------------------------

  @doc """
  Full-screen photo viewer rendered in place (no new tab). The parent LiveView
  owns the state (`nil` or `%{photos: [...], index: i, title: "..."}`) and
  handles `lightbox_close`, `lightbox_prev`, `lightbox_next` and `lightbox_key`
  — see `lightbox_step/2`.
  """
  attr :lightbox, :map, default: nil

  def photo_lightbox(%{lightbox: nil} = assigns), do: ~H""

  def photo_lightbox(assigns) do
    assigns =
      assign(assigns,
        photo: Enum.at(assigns.lightbox.photos, assigns.lightbox.index),
        total: length(assigns.lightbox.photos)
      )

    ~H"""
    <div
      id="photo-lightbox"
      class="fixed inset-0 z-[60] flex items-center justify-center"
      role="dialog"
      aria-modal="true"
      aria-label={"Fotos de #{@lightbox.title}"}
      phx-window-keydown="lightbox_key"
    >
      <%!-- Backdrop: clicking outside the photo closes the viewer --%>
      <div class="absolute inset-0 bg-black/90" phx-click="lightbox_close"></div>

      <figure class="relative z-10 flex flex-col items-center gap-3 px-4 pointer-events-none">
        <img
          src={photo_url(@photo.image_url, :full)}
          alt={@photo.caption || @lightbox.title}
          class="max-h-[80vh] max-w-full sm:max-w-[90vw] object-contain rounded-lg shadow-2xl pointer-events-auto"
        />
        <figcaption class="text-white/90 text-sm text-center max-w-xl">
          <span :if={@photo.caption} class="block">{@photo.caption}</span>
          <span :if={@total > 1} class="text-white/60 tabular-nums">
            {@lightbox.index + 1} / {@total}
          </span>
        </figcaption>
      </figure>

      <button
        type="button"
        phx-click="lightbox_close"
        class="absolute top-4 right-4 z-20 size-11 rounded-full bg-white/10 hover:bg-white/20 text-white flex items-center justify-center"
        aria-label="Cerrar"
      >
        <.icon name="hero-x-mark" class="size-6" />
      </button>
      <%= if @total > 1 do %>
        <button
          type="button"
          phx-click="lightbox_prev"
          class="absolute left-2 sm:left-6 top-1/2 -translate-y-1/2 z-20 size-11 sm:size-12 rounded-full bg-white/10 hover:bg-white/20 text-white flex items-center justify-center"
          aria-label="Foto anterior"
        >
          <.icon name="hero-chevron-left" class="size-6" />
        </button>
        <button
          type="button"
          phx-click="lightbox_next"
          class="absolute right-2 sm:right-6 top-1/2 -translate-y-1/2 z-20 size-11 sm:size-12 rounded-full bg-white/10 hover:bg-white/20 text-white flex items-center justify-center"
          aria-label="Foto siguiente"
        >
          <.icon name="hero-chevron-right" class="size-6" />
        </button>
      <% end %>
    </div>
    """
  end

  @doc """
  Applies a lightbox action (`"close" | "prev" | "next"` or a keyboard key) to
  the lightbox state, returning the new state.
  """
  @spec lightbox_step(map() | nil, String.t()) :: map() | nil
  def lightbox_step(nil, _action), do: nil
  def lightbox_step(_lightbox, action) when action in ["close", "Escape"], do: nil

  def lightbox_step(%{photos: photos, index: i} = lightbox, action)
      when action in ["next", "ArrowRight"],
      do: %{lightbox | index: rem(i + 1, length(photos))}

  def lightbox_step(%{photos: photos, index: i} = lightbox, action)
      when action in ["prev", "ArrowLeft"],
      do: %{lightbox | index: rem(i - 1 + length(photos), length(photos))}

  def lightbox_step(lightbox, _other), do: lightbox

  @doc """
  Sized Cloudinary delivery URL for an uploaded photo (`:thumb` square crop,
  `:cover` 16:10 crop, `:full` up to 1600px). Non-Cloudinary URLs pass through.
  """
  @spec photo_url(String.t(), :thumb | :cover | :full) :: String.t()
  def photo_url(url, size) do
    if String.contains?(url, "res.cloudinary.com/") do
      String.replace(url, "/upload/", "/upload/#{photo_transform(size)}/", global: false)
    else
      url
    end
  end

  defp photo_transform(:thumb), do: "c_fill,g_auto,w_400,h_400,q_auto,f_auto"
  defp photo_transform(:cover), do: "c_fill,g_auto,w_1000,h_625,q_auto,f_auto"
  defp photo_transform(:full), do: "c_limit,w_1600,q_auto,f_auto"
end
