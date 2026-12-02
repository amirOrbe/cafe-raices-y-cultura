defmodule CRC.HR.WorkSchedule do
  @moduledoc """
  A single day-of-week slot in an employee's recurring weekly schedule.

  day_of_week follows ISO 8601: 1 = Monday … 7 = Sunday.
  Each schedule member has at most one entry per day (unique index on
  member_id + day_of_week). See `CRC.HR.ScheduleMember`.

  An entry carries hours, a free-text `label` ("Apoyo", "Caffenol"), or both.
  Only entries with hours count for attendance (late / early checks).
  """
  use Ecto.Schema
  import Ecto.Changeset

  alias CRC.HR.ScheduleMember

  @type t :: %__MODULE__{}

  schema "work_schedules" do
    field :day_of_week, :integer
    field :start_time, :time
    field :end_time, :time
    field :label, :string

    belongs_to :member, ScheduleMember

    timestamps(type: :utc_datetime)
  end

  @spec changeset(t(), map()) :: Ecto.Changeset.t()
  def changeset(schedule, attrs) do
    schedule
    |> cast(attrs, [:member_id, :day_of_week, :start_time, :end_time, :label])
    |> update_change(:label, &trim_label/1)
    |> validate_required([:member_id, :day_of_week], message: "no puede estar en blanco")
    |> validate_inclusion(:day_of_week, 1..7, message: "día inválido")
    |> validate_length(:label, max: 30, message: "máximo 30 caracteres")
    |> validate_hours_paired()
    |> validate_label_or_hours()
    |> validate_end_after_start()
    |> check_constraint(:start_time,
      name: :work_schedules_label_or_hours,
      message: "escribe un horario o una etiqueta"
    )
    |> unique_constraint([:member_id, :day_of_week],
      message: "ya existe un horario para ese día"
    )
  end

  # ---------------------------------------------------------------------------
  # Helpers
  # ---------------------------------------------------------------------------

  @doc "Returns the Spanish name for a day_of_week integer (1–7)."
  @spec day_name(1..7) :: String.t()
  def day_name(1), do: "Lunes"
  def day_name(2), do: "Martes"
  def day_name(3), do: "Miércoles"
  def day_name(4), do: "Jueves"
  def day_name(5), do: "Viernes"
  def day_name(6), do: "Sábado"
  def day_name(7), do: "Domingo"

  @doc "Returns the short Spanish name for a day_of_week integer (1–7)."
  @spec day_short(1..7) :: String.t()
  def day_short(1), do: "Lun"
  def day_short(2), do: "Mar"
  def day_short(3), do: "Mié"
  def day_short(4), do: "Jue"
  def day_short(5), do: "Vie"
  def day_short(6), do: "Sáb"
  def day_short(7), do: "Dom"

  # ---------------------------------------------------------------------------
  # Private
  # ---------------------------------------------------------------------------

  defp validate_hours_paired(changeset) do
    case {get_field(changeset, :start_time), get_field(changeset, :end_time)} do
      {nil, %Time{}} -> add_error(changeset, :start_time, "falta la hora de entrada")
      {%Time{}, nil} -> add_error(changeset, :end_time, "falta la hora de salida")
      _ -> changeset
    end
  end

  defp validate_label_or_hours(changeset) do
    if is_nil(get_field(changeset, :start_time)) and blank?(get_field(changeset, :label)) do
      add_error(changeset, :start_time, "escribe un horario o una etiqueta")
    else
      changeset
    end
  end

  defp trim_label(nil), do: nil
  defp trim_label(label), do: String.trim(label)

  defp blank?(nil), do: true
  defp blank?(str), do: String.trim(str) == ""

  defp validate_end_after_start(changeset) do
    start_time = get_field(changeset, :start_time)
    end_time = get_field(changeset, :end_time)

    if start_time && end_time && Time.compare(end_time, start_time) != :gt do
      add_error(changeset, :end_time, "debe ser después de la hora de entrada")
    else
      changeset
    end
  end
end
