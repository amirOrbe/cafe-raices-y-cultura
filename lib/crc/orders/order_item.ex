defmodule CRC.Orders.OrderItem do
  use Ecto.Schema
  import Ecto.Changeset

  alias CRC.Orders.{Order, OrderItemExclusion}
  alias CRC.Catalog.{MenuItem, Package}
  alias CRC.Inventory.{Product, ProductVariant}

  schema "order_items" do
    field :quantity, :integer, default: 1
    field :notes, :string
    # Short identifier for who at the table ordered this item (e.g. "gorra roja", "señora")
    field :for_person, :string
    field :status, :string, default: "pending"
    # For ingredient extras: the recipe portion size (e.g. 120.000 grams per unit ordered).
    # Nil for regular menu-item orders — stock is deducted via the menu item's recipe.
    field :portion_quantity, :decimal
    # Timing fields — set automatically on status transitions
    field :sent_at, :utc_datetime
    field :ready_at, :utc_datetime
    field :served_at, :utc_datetime
    # Set when a barista claims the item ("Preparar"); status stays "sent"
    field :started_at, :utc_datetime

    # When this item belongs to a package combo, the package price share (overrides menu_item.price for total)
    field :unit_price, :decimal

    # Percentage (0–100) taken off just this line, e.g. day-old bread sold at a markdown.
    field :discount_percentage, :integer, default: 0

    belongs_to :order, Order
    belongs_to :menu_item, MenuItem
    # Nullable: set when this item was added as part of a package combo
    belongs_to :package, Package
    # Nullable: used for ingredient extras added directly (no menu item)
    belongs_to :product, Product
    # Kitchen/barra staff who marked this item ready (nullable)
    belongs_to :marked_ready_by, CRC.Accounts.User, foreign_key: :marked_ready_by_id
    # Barista who is preparing this item right now (nullable)
    belongs_to :started_by, CRC.Accounts.User, foreign_key: :started_by_id
    # Waiter who delivered this item to the table (nullable)
    belongs_to :served_by, CRC.Accounts.User, foreign_key: :served_by_id

    # For ingredient extras: the dish this extra was added for, e.g. "Queso gouda → Sandwich Clásico"
    belongs_to :for_menu_item, CRC.Catalog.MenuItem, foreign_key: :for_menu_item_id

    # Nullable: set when this item represents a variant selection (e.g. "Leche de Avena" for a Matcha)
    belongs_to :variant, ProductVariant
    # Nullable: set on the $0 comp line inserted when a loyalty reward is redeemed
    belongs_to :loyalty_redemption, CRC.CRM.LoyaltyRedemption
    # Ingredients explicitly excluded by the customer (e.g. "sin jitomate")
    has_many :exclusions, OrderItemExclusion

    timestamps(type: :utc_datetime)
  end

  # pending          = added but not yet sent to station
  # sent             = dispatched to cocina/barra, being prepared
  # ready            = prepared and waiting to be picked up by waiter
  # served           = picked up and delivered to the table
  # cancelled        = removed before preparation; stock was restored
  # cancelled_waste  = removed after preparation; stock was NOT restored (food was made)
  @valid_statuses ~w(pending sent ready served cancelled cancelled_waste)

  @doc false
  def changeset(order_item, attrs) do
    order_item
    |> cast(attrs, [
      :quantity,
      :notes,
      :for_person,
      :status,
      :order_id,
      :menu_item_id,
      :product_id,
      :package_id,
      :unit_price,
      :discount_percentage,
      :portion_quantity,
      :sent_at,
      :ready_at,
      :served_at,
      :marked_ready_by_id,
      :served_by_id,
      :for_menu_item_id,
      :variant_id,
      :loyalty_redemption_id
    ])
    |> validate_required([:quantity, :status, :order_id])
    |> validate_item_source()
    |> validate_number(:quantity, greater_than: 0)
    |> validate_number(:discount_percentage,
      greater_than_or_equal_to: 0,
      less_than_or_equal_to: 100,
      message: "debe ser entre 0 y 100"
    )
    |> validate_inclusion(:status, @valid_statuses)
    |> assoc_constraint(:order)
    |> assoc_constraint(:menu_item)
    |> assoc_constraint(:product)
    |> assoc_constraint(:package)
  end

  # An order item must reference either a menu_item OR a product (ingredient extra), not neither.
  defp validate_item_source(changeset) do
    menu_item_id = get_field(changeset, :menu_item_id)
    product_id = get_field(changeset, :product_id)
    variant_id = get_field(changeset, :variant_id)

    if is_nil(menu_item_id) and is_nil(product_id) and is_nil(variant_id) do
      add_error(
        changeset,
        :base,
        "debe referenciar un platillo, un extra de ingrediente, o una variante"
      )
    else
      changeset
    end
  end

  @doc """
  Unit price of a menu-item line after its own discount (`discount_percentage`).
  Starts from the `unit_price` override (package share) or the menu price.
  """
  def effective_unit_price(%__MODULE__{menu_item: %{price: menu_price}} = item) do
    base = item.unit_price || menu_price
    pct = item.discount_percentage || 0

    if pct > 0 do
      base |> Decimal.mult(Decimal.new(100 - pct)) |> Decimal.div(Decimal.new(100))
    else
      base
    end
  end
end
