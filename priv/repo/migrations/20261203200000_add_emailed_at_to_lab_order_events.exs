defmodule CRC.Repo.Migrations.AddEmailedAtToLabOrderEvents do
  use Ecto.Migration

  def change do
    alter table(:lab_order_events) do
      # Set once the customer's status email for this event was handed to the mailer.
      add :emailed_at, :utc_datetime
    end
  end
end
