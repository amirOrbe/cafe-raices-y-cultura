defmodule CRC.Lab.Service do
  @moduledoc "Catalog entry of La Vera Film House: a base service or an extra (+$)."
  use Ecto.Schema
  import Ecto.Changeset

  @kinds ~w(service extra)

  schema "lab_services" do
    field :name, :string
    field :kind, :string, default: "service"
    field :price, :decimal
    field :needs_quote, :boolean, default: false
    field :active, :boolean, default: true
    field :position, :integer, default: 0

    timestamps(type: :utc_datetime)
  end

  def changeset(service, attrs) do
    service
    |> cast(attrs, [:name, :kind, :price, :needs_quote, :active, :position])
    |> validate_required([:name, :kind], message: "no puede estar en blanco")
    |> validate_inclusion(:kind, @kinds, message: "no es una opción válida")
    |> validate_number(:price, greater_than_or_equal_to: 0, message: "no puede ser negativo")
    |> validate_price_or_quote()
  end

  defp validate_price_or_quote(changeset) do
    if get_field(changeset, :needs_quote) || get_field(changeset, :price) do
      changeset
    else
      add_error(changeset, :price, "indica un precio o marca «a cotizar»")
    end
  end
end
