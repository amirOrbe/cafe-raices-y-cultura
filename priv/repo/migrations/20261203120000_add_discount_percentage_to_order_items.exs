defmodule CRC.Repo.Migrations.AddDiscountPercentageToOrderItems do
  use Ecto.Migration

  def change do
    alter table(:order_items) do
      # Per-line discount (0–100), independent from the order-wide discount
      add :discount_percentage, :integer, null: false, default: 0
    end
  end
end
