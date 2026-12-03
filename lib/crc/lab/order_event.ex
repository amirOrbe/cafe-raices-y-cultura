defmodule CRC.Lab.OrderEvent do
  @moduledoc "Chain-of-custody entry: every status change of a lab order."
  use Ecto.Schema

  alias CRC.Accounts.User
  alias CRC.Lab.Order

  schema "lab_order_events" do
    field :from_status, :string
    field :to_status, :string
    field :note, :string
    field :emailed_at, :utc_datetime

    belongs_to :lab_order, Order
    belongs_to :user, User

    timestamps(type: :utc_datetime, updated_at: false)
  end
end
