defmodule CRCWeb.Admin.HorariosLive do
  @moduledoc """
  Admin schedule grid: one row per person on the schedule, one column per
  day, edited like the spreadsheet the admin used before ("5 a 9", "Apoyo",
  "Off").

  The grid has its own roster (`CRC.HR.ScheduleMember`): "Agregar persona"
  searches people with an app account, or adds someone by name only, without
  creating an account. Tapping a name offers "Quitar del horario".

  Tapping a cell opens an inline editor under that row. Saving moves the
  editor to the next day so a whole row can be filled from the phone keyboard
  without closing it. Text is parsed by `CRC.HR.ShiftText`.
  """

  use CRCWeb, :live_view

  alias CRC.Accounts
  alias CRC.HR
  alias CRC.HR.{ScheduleMember, ShiftText, WorkSchedule}

  @days 1..7
  # Mexico City is UTC-6 (no DST since 2023) — see CRC.HR.
  @cdmx_offset_seconds -6 * 3600
  @max_results 6

  # ---------------------------------------------------------------------------
  # Mount
  # ---------------------------------------------------------------------------

  @impl true
  def mount(_params, _session, socket) do
    socket =
      socket
      |> assign(:page_title, "Horarios — Admin")
      |> assign(:days, Enum.to_list(@days))
      |> assign(:today, cdmx_today() |> Date.day_of_week())
      |> assign(:saved_cell, nil)
      |> assign(:person_menu, nil)
      |> assign(:confirm_remove, false)
      |> close_add_panel()
      |> load_members()
      |> close_editor()

    {:ok, socket}
  end

  defp load_members(socket) do
    members = HR.list_schedule_members()

    socket
    |> assign(:members, members)
    |> assign(:short_names, short_names(members))
    |> assign(:grid, HR.work_schedule_grid(Enum.map(members, & &1.id)))
  end

  # ---------------------------------------------------------------------------
  # Events — cells
  # ---------------------------------------------------------------------------

  @impl true
  def handle_event("edit_cell", %{"member" => member_id, "day" => day}, socket) do
    cell = {String.to_integer(member_id), String.to_integer(day)}

    if socket.assigns.editing == cell do
      {:noreply, close_editor(socket)}
    else
      {:noreply, socket |> close_person_menu() |> close_add_panel() |> open_editor(cell)}
    end
  end

  def handle_event("close_cell", _params, socket), do: {:noreply, close_editor(socket)}

  def handle_event("preview", %{"text" => text}, socket) do
    {:noreply, socket |> assign(:cell_text, text) |> assign(:cell_error, nil)}
  end

  def handle_event("save_cell", %{"text" => text}, socket), do: save(socket, text)
  def handle_event("quick", %{"text" => text}, socket), do: save(socket, text)

  def handle_event("schedule_downloaded", _params, socket) do
    {:noreply,
     put_flash(socket, :info, "Imagen descargada. Ya puedes mandarla por WhatsApp Web.")}
  end

  # ---------------------------------------------------------------------------
  # Events — roster
  # ---------------------------------------------------------------------------

  def handle_event("open_add", _params, socket) do
    staff =
      Accounts.list_users()
      |> Enum.reject(&(&1.role not in ["admin", "empleado"] or not &1.is_active))

    socket =
      socket
      |> close_editor()
      |> close_person_menu()
      |> assign(:adding, true)
      |> assign(:staff, staff)
      |> assign(:query, "")
      |> assign(:add_error, nil)

    {:noreply, socket}
  end

  def handle_event("close_add", _params, socket), do: {:noreply, close_add_panel(socket)}

  def handle_event("search_people", %{"q" => query}, socket) do
    {:noreply, socket |> assign(:query, query) |> assign(:add_error, nil)}
  end

  # Enter in the search box: add the only match, or the name-only person.
  def handle_event("add_first", %{"q" => query}, socket) do
    socket = assign(socket, :query, query)

    case {candidates(socket.assigns), guest_name(socket.assigns)} do
      {[user], _} -> add_member(socket, HR.add_user_to_schedule(user.id))
      {[], name} when is_binary(name) -> add_member(socket, HR.add_guest_to_schedule(name))
      _ -> {:noreply, socket}
    end
  end

  def handle_event("add_user", %{"id" => id}, socket) do
    add_member(socket, HR.add_user_to_schedule(String.to_integer(id)))
  end

  def handle_event("add_guest", %{"name" => name}, socket) do
    add_member(socket, HR.add_guest_to_schedule(name))
  end

  def handle_event("toggle_person", %{"member" => member_id}, socket) do
    member_id = String.to_integer(member_id)

    if socket.assigns.person_menu == member_id do
      {:noreply, close_person_menu(socket)}
    else
      socket =
        socket
        |> close_editor()
        |> close_add_panel()
        |> assign(:person_menu, member_id)
        |> assign(:confirm_remove, false)

      {:noreply, socket}
    end
  end

  def handle_event("ask_remove", _params, socket),
    do: {:noreply, assign(socket, :confirm_remove, true)}

  def handle_event("cancel_remove", _params, socket),
    do: {:noreply, assign(socket, :confirm_remove, false)}

  def handle_event("remove_member", %{"member" => member_id}, socket) do
    member = Enum.find(socket.assigns.members, &(to_string(&1.id) == member_id))
    :ok = HR.remove_schedule_member(String.to_integer(member_id))

    socket =
      socket
      |> close_person_menu()
      |> load_members()
      |> put_flash(
        :info,
        "#{member && ScheduleMember.display_name(member)} ya no está en el horario."
      )

    {:noreply, socket}
  end

  defp add_member(socket, {:ok, member}) do
    socket =
      socket
      |> close_add_panel()
      |> load_members()

    # Straight into their Monday, ready to type the first shift.
    {:noreply, open_editor(socket, {member.id, 1})}
  end

  defp add_member(socket, {:error, %Ecto.Changeset{errors: [{_, {message, _}} | _]}}) do
    {:noreply, assign(socket, :add_error, String.capitalize(message) <> ".")}
  end

  defp close_add_panel(socket) do
    socket
    |> assign(:adding, false)
    |> assign(:staff, [])
    |> assign(:query, "")
    |> assign(:add_error, nil)
  end

  defp close_person_menu(socket) do
    socket |> assign(:person_menu, nil) |> assign(:confirm_remove, false)
  end

  # ---------------------------------------------------------------------------
  # Saving
  # ---------------------------------------------------------------------------

  defp save(%{assigns: %{editing: nil}} = socket, _text), do: {:noreply, socket}

  defp save(socket, text) do
    {member_id, day} = cell = socket.assigns.editing

    case HR.put_day_schedule(member_id, day, text) do
      {:ok, schedule} ->
        grid =
          if schedule,
            do: Map.put(socket.assigns.grid, cell, schedule),
            else: Map.delete(socket.assigns.grid, cell)

        socket =
          socket
          |> assign(:grid, grid)
          |> assign(:saved_cell, cell)

        # Spreadsheet flow: Enter moves to the next day of the same person.
        socket =
          if day < 7 do
            socket = open_editor(socket, {member_id, day + 1})
            push_event(socket, "shift-cell:set", %{value: socket.assigns.cell_text})
          else
            close_editor(socket)
          end

        {:noreply, socket}

      {:error, message} ->
        {:noreply, socket |> assign(:cell_text, text) |> assign(:cell_error, message)}
    end
  end

  defp open_editor(socket, cell) do
    socket
    |> assign(:editing, cell)
    |> assign(:cell_text, ShiftText.to_text(socket.assigns.grid[cell]))
    |> assign(:cell_error, nil)
  end

  defp close_editor(socket) do
    socket
    |> assign(:editing, nil)
    |> assign(:cell_text, "")
    |> assign(:cell_error, nil)
  end

  # ---------------------------------------------------------------------------
  # Render
  # ---------------------------------------------------------------------------

  @impl true
  def render(assigns) do
    assigns =
      assigns
      |> assign(:quick_values, quick_values(assigns.grid))
      |> assign(:share_data, share_data(assigns))
      |> assign(:candidates, if(assigns.adding, do: candidates(assigns), else: []))
      |> assign(:guest_name, if(assigns.adding, do: guest_name(assigns)))

    ~H"""
    <div class="min-h-screen bg-base-200">
      <div class="max-w-5xl mx-auto sm:px-6 lg:px-8 py-6 sm:py-8">
        <div class="mb-5 px-2 sm:px-0 flex flex-wrap items-end justify-between gap-3">
          <div class="min-w-0">
            <h1 class="text-2xl font-bold text-base-content">Horarios</h1>
            <p class="text-base-content/70 text-sm mt-1 text-pretty">
              Toca una celda y escribe el turno como en tu hoja: «5 a 9», «Apoyo» u «Off».
            </p>
          </div>
          <div class="flex flex-wrap items-center gap-2">
            <button
              id="open-add-person"
              type="button"
              phx-click={if @adding, do: "close_add", else: "open_add"}
              aria-expanded={to_string(@adding)}
              aria-controls="add-person-panel"
              class={["btn btn-sm gap-2", if(@adding, do: "btn-active", else: "btn-ghost")]}
            >
              <.icon name="hero-user-plus" class="size-4" /> Agregar persona
            </button>
            <%!-- Label/icon swap is done client-side by the ScheduleShare hook:
                 "Compartir" where the phone share sheet accepts images, else "Descargar". --%>
            <button
              :if={@members != []}
              id="share-schedule"
              type="button"
              phx-hook="ScheduleShare"
              data-schedule={share_json(@share_data)}
              disabled={@share_data.rows == []}
              title={
                if @share_data.rows == [], do: "Asigna al menos un turno para compartir el horario"
              }
              class="btn btn-primary btn-sm gap-2"
            >
              <span id="share-schedule-label" phx-update="ignore" class="contents">
                <span data-mode="share" class="hidden items-center gap-2">
                  <.icon name="hero-share" class="size-4" /> Compartir horario
                </span>
                <span data-mode="download" class="inline-flex items-center gap-2">
                  <.icon name="hero-arrow-down-tray" class="size-4" /> Descargar horario
                </span>
              </span>
            </button>
          </div>
        </div>

        <.add_panel
          :if={@adding}
          query={@query}
          candidates={@candidates}
          guest_name={@guest_name}
          error={@add_error}
          staff_left?={@staff != [] and Enum.any?(@staff, &(&1.id not in member_user_ids(@members)))}
        />

        <%= if @members == [] do %>
          <.panel :if={!@adding} class="p-10 text-center">
            <.icon name="hero-user-group" class="size-12 mx-auto mb-3 text-base-content/40" />
            <p class="font-medium text-base-content">Todavía no hay nadie en el horario.</p>
            <p class="text-sm text-base-content/70 mt-1 text-pretty">
              Agrega a quienes trabajan en el café: con su cuenta de la app o solo con su nombre.
            </p>
            <button type="button" phx-click="open_add" class="btn btn-primary btn-sm gap-2 mt-4">
              <.icon name="hero-user-plus" class="size-4" /> Agregar persona
            </button>
          </.panel>
        <% else %>
          <.panel class="overflow-hidden">
            <div class="overflow-x-auto">
              <table class="w-full min-w-[20rem] table-fixed border-collapse text-[13px] sm:text-sm tabular-nums">
                <thead>
                  <tr class="border-b border-base-300 bg-base-200/60">
                    <th class="w-[4.25rem] sm:w-36 sticky left-0 z-10 bg-base-200 px-2 py-2.5 text-left">
                      <span class="sr-only">Persona</span>
                    </th>
                    <th
                      :for={day <- @days}
                      scope="col"
                      class={[
                        "py-2.5 px-0.5 text-center text-xs sm:text-[13px] font-semibold border-l border-base-300",
                        if(day == @today,
                          do: "text-primary bg-primary/10",
                          else: "text-base-content/75"
                        )
                      ]}
                    >
                      <span class="lg:hidden">{WorkSchedule.day_short(day)}</span>
                      <span class="hidden lg:inline">{WorkSchedule.day_name(day)}</span>
                      <span :if={day == @today} class="sr-only">(hoy)</span>
                    </th>
                    <th class="w-0 sm:w-20 p-0 sm:py-2.5 sm:px-3 text-right text-xs font-semibold text-base-content/75 sm:border-l border-base-300">
                      <span class="hidden sm:inline">Horas</span>
                    </th>
                  </tr>
                </thead>
                <tbody>
                  <%= for member <- @members do %>
                    <tr id={"member-#{member.id}"} class="border-b border-base-300">
                      <th
                        scope="row"
                        class="sticky left-0 z-10 bg-base-100 p-0 text-left align-middle"
                      >
                        <button
                          type="button"
                          phx-click="toggle_person"
                          phx-value-member={member.id}
                          title={ScheduleMember.display_name(member)}
                          aria-expanded={to_string(@person_menu == member.id)}
                          class={[
                            "w-full min-h-11 sm:min-h-12 pl-2 pr-1 py-1 text-left hover:bg-base-200 transition-colors",
                            "focus-visible:outline-2 focus-visible:-outline-offset-2 focus-visible:outline-primary",
                            @person_menu == member.id && "bg-primary/10"
                          ]}
                        >
                          <span class="flex items-center gap-1 font-semibold text-base-content">
                            <span class="truncate">{@short_names[member.id]}</span>
                            <.icon
                              :if={is_nil(member.user_id)}
                              name="hero-user-minus"
                              class="hidden sm:inline-block size-3.5 shrink-0 text-base-content/50"
                            />
                          </span>
                          <span class="block sm:hidden text-[11px] font-normal text-base-content/65">
                            {ShiftText.format_minutes(week_minutes(@grid, member.id))}
                          </span>
                        </button>
                      </th>
                      <td
                        :for={day <- @days}
                        class={[
                          "p-0 border-l border-base-300 align-middle",
                          day == @today && "bg-primary/5"
                        ]}
                      >
                        <.cell
                          member_id={member.id}
                          short_name={@short_names[member.id]}
                          day={day}
                          schedule={@grid[{member.id, day}]}
                          editing={@editing == {member.id, day}}
                          saved={@saved_cell == {member.id, day}}
                        />
                      </td>
                      <td class="p-0 sm:px-2 text-right text-base-content/75 sm:border-l border-base-300">
                        <span class="hidden sm:inline">
                          {ShiftText.format_minutes(week_minutes(@grid, member.id))}
                        </span>
                      </td>
                    </tr>
                    <tr :if={@person_menu == member.id}>
                      <td colspan="9" class="p-0 border-b border-base-300 bg-base-200/70">
                        <.person_menu member={member} confirm_remove={@confirm_remove} />
                      </td>
                    </tr>
                    <tr :if={editing_member(@editing) == member.id}>
                      <td colspan="9" class="p-0 border-b border-base-300 bg-base-200/70">
                        <.editor
                          name={@short_names[member.id]}
                          day={elem(@editing, 1)}
                          text={@cell_text}
                          error={@cell_error}
                          quick_values={@quick_values}
                        />
                      </td>
                    </tr>
                  <% end %>
                </tbody>
                <tfoot>
                  <tr class="bg-base-200/60 text-xs text-base-content/70">
                    <th class="sticky left-0 z-10 bg-base-200 px-2 py-2 text-left font-medium">
                      Personas
                    </th>
                    <td
                      :for={day <- @days}
                      class={[
                        "py-2 text-center border-l border-base-300",
                        day == @today && "bg-primary/10 text-primary font-semibold"
                      ]}
                    >
                      {day_count(@grid, day)}
                    </td>
                    <td class="p-0 sm:px-2 text-right sm:border-l border-base-300">
                      <span class="hidden sm:inline">
                        {ShiftText.format_minutes(total_minutes(@grid))}
                      </span>
                    </td>
                  </tr>
                </tfoot>
              </table>
            </div>
          </.panel>

          <p class="mt-3 px-2 sm:px-0 text-xs text-base-content/65 text-pretty">
            Las horas de 1 a 6 se leen como tarde («5 a 9» = 17:00 a 21:00). Toca un nombre para
            quitarlo del horario. Los días con solo etiqueta, como «Apoyo», y las personas sin
            cuenta en la app no cuentan para asistencia.
          </p>
        <% end %>
      </div>
    </div>
    """
  end

  # "Agregar persona": search app accounts, or add someone by name only.
  attr :query, :string, required: true
  attr :candidates, :list, required: true
  attr :guest_name, :string, default: nil
  attr :error, :string, default: nil
  attr :staff_left?, :boolean, required: true

  defp add_panel(assigns) do
    ~H"""
    <.panel id="add-person-panel" class="mb-4 p-4 sm:p-5">
      <div class="flex items-center justify-between gap-2 mb-3">
        <h2 class="font-semibold text-base-content">Agregar persona al horario</h2>
        <button
          type="button"
          phx-click="close_add"
          class="btn btn-ghost btn-xs btn-square"
          aria-label="Cerrar"
        >
          <.icon name="hero-x-mark" class="size-4" />
        </button>
      </div>

      <%!-- The wrapping label draws the focus ring (daisyUI :focus-within); the
           inner input opts out of the global :focus-visible outline inline, since
           that rule is unlayered and beats Tailwind utilities. --%>
      <form id="add-person-form" phx-change="search_people" phx-submit="add_first">
        <label class="input input-bordered flex items-center gap-2 w-full">
          <.icon name="hero-magnifying-glass" class="size-4 shrink-0 text-base-content/60" />
          <input
            id="add-person-q"
            name="q"
            type="text"
            inputmode="search"
            value={@query}
            phx-debounce="150"
            phx-mounted={Phoenix.LiveView.JS.focus()}
            placeholder="Busca su nombre o escribe uno nuevo"
            autocomplete="off"
            autocapitalize="words"
            enterkeyhint="done"
            maxlength="40"
            aria-label="Nombre de la persona"
            class="grow min-w-0 text-base sm:text-sm"
            style="outline: none"
          />
        </label>
      </form>

      <p :if={@error} class="mt-2 flex items-center gap-1.5 text-xs text-error">
        <.icon name="hero-exclamation-circle" class="size-4 shrink-0" /> {@error}
      </p>

      <ul
        :if={@candidates != []}
        class="mt-3 divide-y divide-base-200 rounded-xl border border-base-300 overflow-hidden"
      >
        <li :for={user <- @candidates}>
          <button
            type="button"
            phx-click="add_user"
            phx-value-id={user.id}
            class="w-full flex items-center gap-3 px-3 py-2.5 text-left bg-base-100 hover:bg-base-200 transition-colors focus-visible:outline-2 focus-visible:-outline-offset-2 focus-visible:outline-primary"
          >
            <span class="size-8 rounded-full bg-primary/15 text-primary font-bold text-sm flex items-center justify-center shrink-0">
              {user.name |> String.first() |> String.upcase()}
            </span>
            <span class="min-w-0 flex-1">
              <span class="block truncate text-sm font-medium text-base-content">{user.name}</span>
              <span class="block text-xs text-base-content/65">
                Cuenta en la app · {role_name(user.role)}
              </span>
            </span>
            <span class="text-sm font-semibold text-primary shrink-0">Agregar</span>
          </button>
        </li>
      </ul>

      <button
        :if={@guest_name}
        id="add-guest"
        type="button"
        phx-click="add_guest"
        phx-value-name={@guest_name}
        class="mt-3 w-full flex items-center gap-3 px-3 py-2.5 rounded-xl border border-dashed border-base-300 text-left hover:bg-base-200 transition-colors focus-visible:outline-2 focus-visible:-outline-offset-2 focus-visible:outline-primary"
      >
        <span class="size-8 rounded-full bg-accent/25 flex items-center justify-center shrink-0">
          <.icon name="hero-plus" class="size-4 text-base-content" />
        </span>
        <span class="min-w-0 flex-1">
          <span class="block truncate text-sm font-medium text-base-content">
            Agregar «{@guest_name}» sin cuenta
          </span>
          <span class="block text-xs text-base-content/65 text-pretty">
            Solo aparece en el horario; no se le crea cuenta en la app.
          </span>
        </span>
      </button>

      <p
        :if={@candidates == [] and is_nil(@guest_name) and String.trim(@query) == ""}
        class="mt-3 text-sm text-base-content/70 text-pretty"
      >
        {if @staff_left?,
          do: "Escribe para buscar a alguien con cuenta, o el nombre de alguien nuevo.",
          else:
            "Todas las personas con cuenta ya están en el horario. Escribe un nombre para agregar a alguien sin cuenta."}
      </p>
    </.panel>
    """
  end

  # Row menu under a person's name: who they are and "Quitar del horario".
  attr :member, :map, required: true
  attr :confirm_remove, :boolean, required: true

  defp person_menu(assigns) do
    ~H"""
    <div class="px-3 py-3 sm:px-4 sm:py-4 flex flex-col sm:flex-row sm:items-center gap-3">
      <div class="min-w-0 flex-1">
        <p class="text-sm font-semibold text-base-content truncate">
          {ScheduleMember.display_name(@member)}
        </p>
        <p class="text-xs text-base-content/70 text-pretty">
          {if @member.user_id,
            do:
              "Tiene cuenta en la app: ve su horario en «Mi horario» y sus turnos cuentan para asistencia.",
            else: "Sin cuenta en la app: solo aparece en el horario."}
        </p>
      </div>

      <%= if @confirm_remove do %>
        <div class="flex flex-wrap items-center gap-2">
          <p class="text-xs text-base-content/80 w-full sm:w-auto">
            Se borran sus turnos de este horario{if @member.user_id, do: "; su cuenta no se toca"}.
          </p>
          <button
            type="button"
            phx-click="remove_member"
            phx-value-member={@member.id}
            class="btn btn-error btn-sm"
          >
            Sí, quitar
          </button>
          <button type="button" phx-click="cancel_remove" class="btn btn-ghost btn-sm">
            Cancelar
          </button>
        </div>
      <% else %>
        <div class="flex items-center gap-2">
          <button type="button" phx-click="ask_remove" class="btn btn-ghost btn-sm text-error gap-1.5">
            <.icon name="hero-user-minus" class="size-4" /> Quitar del horario
          </button>
          <button
            type="button"
            phx-click="toggle_person"
            phx-value-member={@member.id}
            class="btn btn-ghost btn-xs btn-square"
            aria-label="Cerrar"
          >
            <.icon name="hero-x-mark" class="size-4" />
          </button>
        </div>
      <% end %>
    </div>
    """
  end

  # A single grid cell: hours, a label, both, or "Off".
  attr :member_id, :integer, required: true
  attr :short_name, :string, required: true
  attr :day, :integer, required: true
  attr :schedule, :any, required: true
  attr :editing, :boolean, required: true
  attr :saved, :boolean, required: true

  defp cell(assigns) do
    assigns =
      assigns
      |> assign(:label, assigns.schedule && assigns.schedule.label)
      |> assign(
        :hours,
        assigns.schedule &&
          ShiftText.hours(assigns.schedule.start_time, assigns.schedule.end_time)
      )

    ~H"""
    <button
      type="button"
      phx-click="edit_cell"
      phx-value-member={@member_id}
      phx-value-day={@day}
      aria-label={"#{@short_name}, #{WorkSchedule.day_name(@day)}: #{cell_summary(@schedule)}. Editar"}
      aria-expanded={to_string(@editing)}
      class={[
        "w-full min-h-11 sm:min-h-12 px-0.5 py-1 flex flex-col items-center justify-center text-center leading-tight transition-colors",
        "hover:bg-base-200 focus-visible:outline-2 focus-visible:-outline-offset-2 focus-visible:outline-primary",
        @label && !@editing && "bg-accent/20",
        @editing && "bg-primary/10 ring-2 ring-inset ring-primary",
        @saved && "cell-saved"
      ]}
    >
      <%= cond do %>
        <% @schedule == nil -> %>
          <span class="text-xs sm:text-sm text-base-content/60">Off</span>
        <% @label && @hours -> %>
          <span class="w-full truncate text-[11px] font-semibold text-base-content/80">{@label}</span>
          <span class={hours_class(@hours)}>{@hours}</span>
        <% @label -> %>
          <span
            lang="es"
            class="w-full line-clamp-2 break-words hyphens-auto text-[11px] sm:text-[13px] font-semibold text-base-content"
          >
            {@label}
          </span>
        <% true -> %>
          <span class={hours_class(@hours)}>{@hours}</span>
      <% end %>
    </button>
    """
  end

  # Inline editor shown under the row being edited.
  attr :name, :string, required: true
  attr :day, :integer, required: true
  attr :text, :string, required: true
  attr :error, :string, default: nil
  attr :quick_values, :list, required: true

  defp editor(assigns) do
    assigns = assign(assigns, :preview, preview(assigns.text))

    ~H"""
    <form
      id="shift-cell-form"
      phx-change="preview"
      phx-submit="save_cell"
      class="px-3 py-3 sm:px-4 sm:py-4 space-y-2.5"
    >
      <div class="flex items-center justify-between gap-2">
        <label for="shift-cell-input" class="text-sm font-semibold text-base-content">
          {@name} · {WorkSchedule.day_name(@day)}
        </label>
        <button
          type="button"
          phx-click="close_cell"
          class="btn btn-ghost btn-xs btn-square"
          aria-label="Cerrar editor"
        >
          <.icon name="hero-x-mark" class="size-4" />
        </button>
      </div>

      <div class="flex gap-2">
        <input
          id="shift-cell-input"
          name="text"
          type="text"
          value={@text}
          phx-hook="ShiftCellInput"
          phx-debounce="120"
          placeholder="5 a 9, Apoyo, Off…"
          autocomplete="off"
          autocapitalize="sentences"
          enterkeyhint={if @day < 7, do: "next", else: "done"}
          maxlength="45"
          aria-describedby="shift-cell-preview"
          aria-invalid={to_string(@error != nil)}
          class={[
            "input input-bordered input-sm sm:input-md flex-1 min-w-0 text-base sm:text-sm",
            @error && "input-error"
          ]}
        />
        <button type="submit" class="btn btn-primary btn-sm sm:btn-md">
          {if @day < 7, do: "Guardar y seguir", else: "Guardar"}
        </button>
      </div>

      <p
        id="shift-cell-preview"
        aria-live="polite"
        class={[
          "flex items-start gap-1.5 text-xs min-h-4",
          if(@error || match?({:error, _}, @preview),
            do: "text-error",
            else: "text-base-content/75"
          )
        ]}
      >
        <.icon
          name={
            if @error || match?({:error, _}, @preview),
              do: "hero-exclamation-circle",
              else: "hero-clock"
          }
          class="size-4 shrink-0"
        />
        <span>{@error || preview_text(@preview)}</span>
      </p>

      <div class="flex flex-wrap gap-1.5">
        <button
          :for={value <- @quick_values}
          type="button"
          phx-click="quick"
          phx-value-text={value}
          class="btn btn-xs btn-outline border-base-300 bg-base-100 font-medium normal-case"
        >
          {value}
        </button>
      </div>
    </form>
    """
  end

  # ---------------------------------------------------------------------------
  # Private helpers
  # ---------------------------------------------------------------------------

  defp editing_member({member_id, _day}), do: member_id
  defp editing_member(nil), do: nil

  defp member_user_ids(members), do: members |> Enum.map(& &1.user_id) |> Enum.reject(&is_nil/1)

  # App accounts not yet on the grid whose name matches every word typed.
  defp candidates(%{staff: staff, members: members, query: query}) do
    taken = MapSet.new(member_user_ids(members))
    words = query |> normalize() |> String.split()

    staff
    |> Enum.reject(&MapSet.member?(taken, &1.id))
    |> Enum.filter(fn user ->
      name = normalize(user.name)
      Enum.all?(words, &String.contains?(name, &1))
    end)
    |> Enum.take(@max_results)
  end

  # The typed name, offered as a name-only person unless it's blank or that
  # exact name is already on the grid or among the matching accounts.
  defp guest_name(%{query: query, members: members} = assigns) do
    name = query |> String.trim() |> String.replace(~r/\s+/u, " ")
    key = normalize(name)

    taken? =
      Enum.any?(members, &(normalize(ScheduleMember.display_name(&1)) == key)) or
        Enum.any?(candidates(assigns), &(normalize(&1.name) == key))

    if name == "" or taken?, do: nil, else: name
  end

  defp normalize(text) do
    text
    |> String.normalize(:nfd)
    |> String.replace(~r/\p{Mn}/u, "")
    |> String.downcase()
    |> String.trim()
  end

  defp role_name("admin"), do: "Admin"
  defp role_name(_), do: "Empleado"

  defp preview(text), do: ShiftText.parse(text)

  defp preview_text({:ok, :off}), do: "Descanso este día."

  defp preview_text({:ok, %{label: label, start_time: nil}}),
    do: "«#{label}» sin horas: ese día no cuenta para retardos."

  defp preview_text({:ok, %{label: label} = parsed}) do
    span =
      "#{fmt24(parsed.start_time)} a #{fmt24(parsed.end_time)} · " <>
        ShiftText.format_minutes(ShiftText.minutes(parsed))

    if label, do: "«#{label}» · " <> span, else: span
  end

  defp preview_text({:error, message}), do: message

  defp fmt24(%Time{} = t), do: Calendar.strftime(t, "%H:%M")

  # "10 a 2" stays on one line even in a 40px phone column; longer ones
  # with minutes ("8:30 a 2:30") are allowed to wrap.
  defp hours_class(hours) do
    [
      "font-medium text-base-content text-xs sm:text-sm",
      String.length(hours) <= 7 && "whitespace-nowrap tracking-tight"
    ]
  end

  defp cell_summary(nil), do: "descanso"
  defp cell_summary(schedule), do: ShiftText.to_text(schedule)

  defp week_minutes(grid, member_id) do
    Enum.reduce(@days, 0, &(ShiftText.minutes(grid[{member_id, &1}]) + &2))
  end

  defp total_minutes(grid),
    do: grid |> Map.values() |> Enum.map(&ShiftText.minutes/1) |> Enum.sum()

  defp day_count(grid, day), do: Enum.count(grid, fn {{_uid, d}, _} -> d == day end)

  # "Off" plus the shifts already used in the grid, most frequent first —
  # one tap fills the cell and moves on.
  defp quick_values(grid) do
    used =
      grid
      |> Map.values()
      |> Enum.map(&ShiftText.to_text/1)
      |> Enum.frequencies()
      |> Enum.sort_by(fn {text, n} -> {-n, text} end)
      |> Enum.map(&elem(&1, 0))
      |> Enum.take(6)

    ["Off" | used]
  end

  # First names, as on the spreadsheet; adds the next initial when two
  # people share a first name ("Diego R.", "Diego M."), and falls back to
  # the full name if that still collides.
  defp short_names(members) do
    names = Map.new(members, &{&1.id, ScheduleMember.display_name(&1)})
    firsts = names |> Map.values() |> Enum.frequencies_by(&first_name/1)

    with_initials =
      Map.new(names, fn {id, name} -> {id, disambiguate(name, firsts[first_name(name)])} end)

    counts = with_initials |> Map.values() |> Enum.frequencies()

    Map.new(with_initials, fn {id, short} ->
      if counts[short] > 1, do: {id, names[id]}, else: {id, short}
    end)
  end

  defp disambiguate(name, 1), do: first_name(name)

  defp disambiguate(name, _count) do
    case name |> String.split() |> Enum.at(1) do
      nil -> first_name(name)
      second -> "#{first_name(name)} #{String.first(second)}."
    end
  end

  defp first_name(name), do: name |> String.split() |> List.first() || name

  # Data for the shareable image drawn client-side (ScheduleShare hook).
  # Only people with at least one shift appear; everyone else is all "Off".
  defp share_data(%{members: members, grid: grid, short_names: names}) do
    rows =
      members
      |> Enum.filter(fn member -> Enum.any?(@days, &grid[{member.id, &1}]) end)
      |> Enum.map(fn member ->
        %{
          name: names[member.id],
          cells:
            Enum.map(@days, fn day ->
              case grid[{member.id, day}] do
                nil -> nil
                s -> %{label: s.label, hours: ShiftText.hours(s.start_time, s.end_time)}
              end
            end)
        }
      end)

    %{
      days: Enum.map(@days, &WorkSchedule.day_short/1),
      updated: updated_text(grid),
      rows: rows
    }
  end

  defp share_json(data), do: Jason.encode!(data)

  @months ~w(ene feb mar abr may jun jul ago sep oct nov dic)

  defp updated_text(grid) when map_size(grid) == 0, do: nil

  defp updated_text(grid) do
    date =
      grid
      |> Map.values()
      |> Enum.map(& &1.updated_at)
      |> Enum.max(DateTime)
      |> DateTime.add(@cdmx_offset_seconds, :second)
      |> DateTime.to_date()

    "Actualizado el #{date.day} #{Enum.at(@months, date.month - 1)} #{date.year}"
  end

  defp cdmx_today do
    DateTime.utc_now() |> DateTime.add(@cdmx_offset_seconds, :second) |> DateTime.to_date()
  end
end
