defmodule CRC.Lab.Roll do
  @moduledoc """
  One roll inside a lab order. Prices are a snapshot taken at reception so that
  later catalog edits never change what a customer was quoted.
  """
  use Ecto.Schema
  import Ecto.Changeset

  alias CRC.Lab.{Order, Service}

  @formats ~w(35mm 120 otro)

  schema "lab_rolls" do
    field :format, :string, default: "35mm"
    field :film_label, :string
    field :service_name, :string
    field :service_price, :decimal
    field :extras, {:array, :map}, default: []
    field :line_total, :decimal

    belongs_to :lab_order, Order
    belongs_to :service, Service

    timestamps(type: :utc_datetime)
  end

  def formats, do: @formats

  def changeset(roll, attrs) do
    roll
    |> cast(attrs, [
      :format,
      :film_label,
      :service_id,
      :service_name,
      :service_price,
      :extras,
      :line_total
    ])
    |> validate_required([:format, :service_name, :service_price, :line_total])
    |> validate_inclusion(:format, @formats)
  end
end
