defmodule CRC.Lab.Order do
  @moduledoc """
  A customer's bag of rolls for La Vera Film House. One short `code` goes on the
  physical bag; `tracking_token` (long, random) goes in the public URL.
  """
  use Ecto.Schema
  import Ecto.Changeset

  alias CRC.Accounts.User
  alias CRC.CRM.Customer
  alias CRC.Lab.{OrderEvent, Roll}

  @statuses ~w(recibido recogido en_proceso listo devuelto entregado cancelado)
  @origins ~w(mostrador domicilio)
  @payment_methods ~w(efectivo tarjeta transferencia)

  schema "lab_orders" do
    field :code, :string
    field :tracking_token, :string
    field :origin, :string, default: "mostrador"
    field :pickup_address, :string
    field :status, :string
    field :total, :decimal, default: 0
    field :payment_status, :string, default: "pendiente"
    field :payment_method, :string
    field :paid_at, :utc_datetime
    field :notes, :string

    belongs_to :customer, Customer
    belongs_to :created_by, User
    has_many :rolls, Roll, foreign_key: :lab_order_id
    has_many :events, OrderEvent, foreign_key: :lab_order_id

    timestamps(type: :utc_datetime)
  end

  def statuses, do: @statuses
  def payment_methods, do: @payment_methods

  @doc false
  def create_changeset(order, attrs) do
    order
    |> cast(attrs, [:customer_id, :origin, :pickup_address, :notes])
    |> validate_required([:customer_id], message: "elige un cliente")
    |> validate_inclusion(:origin, @origins)
    |> validate_length(:notes, max: 500, message: "máximo 500 caracteres")
    |> validate_pickup_address()
    |> foreign_key_constraint(:customer_id)
  end

  defp validate_pickup_address(changeset) do
    if get_field(changeset, :origin) == "domicilio" do
      validate_required(changeset, [:pickup_address],
        message: "indica la dirección de recolección"
      )
    else
      changeset
    end
  end

  @doc false
  def payment_changeset(order, attrs) do
    order
    |> cast(attrs, [:payment_method])
    |> validate_required([:payment_method], message: "elige cómo pagó")
    |> validate_inclusion(:payment_method, @payment_methods, message: "no es una opción válida")
  end
end
