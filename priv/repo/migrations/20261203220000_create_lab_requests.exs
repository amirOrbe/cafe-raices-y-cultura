defmodule CRC.Repo.Migrations.CreateLabRequests do
  use Ecto.Migration

  def change do
    # A CRM customer may belong to one self-registered account (linked only after the
    # account's email is confirmed).
    alter table(:customers) do
      add :user_id, references(:users, on_delete: :nilify_all)
    end

    create unique_index(:customers, [:user_id])

    # Home-pickup requests from customers. A real lab order (with its LV-XXXX code) only
    # exists once the lab owner actually collects the rolls.
    create table(:lab_requests) do
      add :customer_id, references(:customers, on_delete: :delete_all), null: false
      add :status, :string, null: false, default: "solicitada"
      add :pickup_address, :text, null: false
      add :preferred_window, :string
      add :notes, :text
      add :rolls, {:array, :map}, null: false, default: []
      add :scheduled_on, :date
      add :response_note, :text
      add :decided_by_id, references(:users, on_delete: :nilify_all)
      add :decided_at, :utc_datetime
      add :lab_order_id, references(:lab_orders, on_delete: :nilify_all)

      timestamps(type: :utc_datetime)
    end

    create index(:lab_requests, [:customer_id])
    create index(:lab_requests, [:status])
    create unique_index(:lab_requests, [:lab_order_id])
  end
end
