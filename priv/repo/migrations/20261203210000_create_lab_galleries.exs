defmodule CRC.Repo.Migrations.CreateLabGalleries do
  use Ecto.Migration

  def change do
    create table(:lab_galleries) do
      add :lab_order_id, references(:lab_orders, on_delete: :delete_all), null: false

      # Nil until the lab owner publishes; the customer link lives from published_at to expires_at.
      add :published_at, :utc_datetime
      add :expires_at, :utc_datetime
      add :reminded_at, :utc_datetime
      # Set once every object has been deleted from storage.
      add :purged_at, :utc_datetime

      timestamps(type: :utc_datetime)
    end

    create unique_index(:lab_galleries, [:lab_order_id])
    create index(:lab_galleries, [:expires_at])

    create table(:lab_files) do
      add :lab_gallery_id, references(:lab_galleries, on_delete: :delete_all), null: false
      add :kind, :string, null: false
      # Random object keys: the original filename only lives here, never in storage.
      add :key, :string, null: false
      add :thumb_key, :string
      add :filename, :string, null: false
      add :content_type, :string
      add :byte_size, :bigint, null: false
      add :position, :integer, null: false, default: 0

      timestamps(type: :utc_datetime)
    end

    create index(:lab_files, [:lab_gallery_id])
    create unique_index(:lab_files, [:key])
  end
end
