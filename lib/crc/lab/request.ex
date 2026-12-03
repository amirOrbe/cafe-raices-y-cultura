defmodule CRC.Lab.Request do
  @moduledoc """
  A customer's request for La Vera to collect film at their address.

  Lifecycle: `solicitada` → `aceptada` (scheduled) → `recogiendo` (transient claim while the
  bag is being created) → `completada` (a real `lab_order` exists), or `rechazada` /
  `cancelada`. The bag code (LV-XXXX) is created only at real pickup.
  """
  use Ecto.Schema

  alias CRC.CRM.Customer
  alias CRC.Lab.Order

  @statuses ~w(solicitada aceptada recogiendo completada rechazada cancelada)

  schema "lab_requests" do
    field :status, :string, default: "solicitada"
    field :pickup_address, :string
    field :preferred_window, :string
    field :notes, :string
    # [%{"format" => "35mm", "service_id" => 1, "film_label" => nil, "extra_ids" => [3]}]
    field :rolls, {:array, :map}, default: []
    field :scheduled_on, :date
    field :response_note, :string
    field :decided_at, :utc_datetime

    belongs_to :customer, Customer
    belongs_to :decided_by, CRC.Accounts.User
    belongs_to :lab_order, Order

    timestamps(type: :utc_datetime)
  end

  def statuses, do: @statuses
  def open_statuses, do: ~w(solicitada aceptada recogiendo)
end
