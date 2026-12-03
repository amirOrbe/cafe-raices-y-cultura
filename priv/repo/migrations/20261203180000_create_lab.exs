defmodule CRC.Repo.Migrations.CreateLab do
  use Ecto.Migration

  def change do
    create table(:lab_services) do
      add :name, :string, null: false
      add :kind, :string, null: false, default: "service"
      add :price, :decimal, precision: 10, scale: 2
      add :needs_quote, :boolean, null: false, default: false
      add :active, :boolean, null: false, default: true
      add :position, :integer, null: false, default: 0

      timestamps(type: :utc_datetime)
    end

    create table(:lab_orders) do
      add :code, :string, null: false
      add :tracking_token, :string, null: false
      add :customer_id, references(:customers, on_delete: :restrict), null: false
      add :origin, :string, null: false, default: "mostrador"
      add :pickup_address, :string
      add :status, :string, null: false
      add :total, :decimal, precision: 10, scale: 2, null: false, default: 0
      add :payment_status, :string, null: false, default: "pendiente"
      add :payment_method, :string
      add :paid_at, :utc_datetime
      add :notes, :text
      add :created_by_id, references(:users, on_delete: :nilify_all)

      timestamps(type: :utc_datetime)
    end

    create unique_index(:lab_orders, [:code])
    create unique_index(:lab_orders, [:tracking_token])
    create index(:lab_orders, [:customer_id])
    create index(:lab_orders, [:status])

    create table(:lab_rolls) do
      add :lab_order_id, references(:lab_orders, on_delete: :delete_all), null: false
      add :format, :string, null: false, default: "35mm"
      add :film_label, :string
      add :service_id, references(:lab_services, on_delete: :nilify_all)
      add :service_name, :string, null: false
      add :service_price, :decimal, precision: 10, scale: 2, null: false
      add :extras, {:array, :map}, null: false, default: []
      add :line_total, :decimal, precision: 10, scale: 2, null: false

      timestamps(type: :utc_datetime)
    end

    create index(:lab_rolls, [:lab_order_id])

    create table(:lab_order_events) do
      add :lab_order_id, references(:lab_orders, on_delete: :delete_all), null: false
      add :from_status, :string
      add :to_status, :string, null: false
      add :note, :string
      add :user_id, references(:users, on_delete: :nilify_all)

      timestamps(type: :utc_datetime, updated_at: false)
    end

    create index(:lab_order_events, [:lab_order_id])

    # Prices as published by La Vera Film House (2026-12). Editable from the lab screen.
    execute(
      """
      INSERT INTO lab_services (name, kind, price, needs_quote, position, inserted_at, updated_at) VALUES
        ('Revelado', 'service', 100, false, 1, now(), now()),
        ('Escaneo (JPEG o TIFF)', 'service', 100, false, 2, now(), now()),
        ('Revelado y digitalizado (JPEG o TIFF)', 'service', 180, false, 3, now(), now()),
        ('Impresión fina en papel de algodón', 'service', NULL, true, 4, now(), now()),
        ('Película con remjet (ECN2)', 'extra', 30, false, 5, now(), now()),
        ('Servicio express (24 hrs)', 'extra', 50, false, 6, now(), now()),
        ('Servicio ultraexpress (mismo día)', 'extra', 100, false, 7, now(), now())
      """,
      "DELETE FROM lab_services"
    )
  end
end
