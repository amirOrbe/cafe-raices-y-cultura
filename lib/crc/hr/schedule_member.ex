defmodule CRC.HR.ScheduleMember do
  @moduledoc """
  A person on the admin schedule grid.

  Either linked to an app account (`user_id`) — their shifts then count for
  attendance and show in "Mi horario" — or just a `name`, for support staff
  who don't have (and don't need) an account.
  """
  use Ecto.Schema
  import Ecto.Changeset

  alias CRC.Accounts.User
  alias CRC.HR.WorkSchedule

  @type t :: %__MODULE__{}

  schema "schedule_members" do
    field :name, :string

    belongs_to :user, User
    has_many :work_schedules, WorkSchedule, foreign_key: :member_id

    timestamps(type: :utc_datetime)
  end

  @doc "Changeset for a name-only member (no app account)."
  @spec guest_changeset(t(), map()) :: Ecto.Changeset.t()
  def guest_changeset(member, attrs) do
    member
    |> cast(attrs, [:name])
    |> update_change(:name, &(&1 |> String.trim() |> String.replace(~r/\s+/u, " ")))
    |> validate_required([:name], message: "escribe su nombre")
    |> validate_length(:name, max: 40, message: "máximo 40 caracteres")
  end

  @doc "Changeset linking an app account."
  @spec user_changeset(t(), map()) :: Ecto.Changeset.t()
  def user_changeset(member, attrs) do
    member
    |> cast(attrs, [:user_id])
    |> validate_required([:user_id])
    |> unique_constraint(:user_id, message: "ya está en el horario")
  end

  @doc "Name shown in the grid: the account's name, or the typed name."
  @spec display_name(t()) :: String.t()
  def display_name(%__MODULE__{user: %User{name: name}}), do: name
  def display_name(%__MODULE__{name: name}), do: name
end
