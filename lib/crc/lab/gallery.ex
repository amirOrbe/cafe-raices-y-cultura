defmodule CRC.Lab.Gallery do
  @moduledoc "Photos of one lab order. The customer link is valid from `published_at` until `expires_at`."
  use Ecto.Schema

  alias CRC.Lab.{Order, StoredFile}

  schema "lab_galleries" do
    field :published_at, :utc_datetime
    field :expires_at, :utc_datetime
    field :reminded_at, :utc_datetime
    field :purged_at, :utc_datetime

    belongs_to :lab_order, Order
    has_many :files, StoredFile, foreign_key: :lab_gallery_id

    timestamps(type: :utc_datetime)
  end
end
