defmodule CRC.Lab.StoredFile do
  @moduledoc "One stored object of a gallery: a JPEG photo (with optional thumbnail) or an archive (zip)."
  use Ecto.Schema

  alias CRC.Lab.Gallery

  schema "lab_files" do
    field :kind, :string
    field :key, :string
    field :thumb_key, :string
    field :filename, :string
    field :content_type, :string
    field :byte_size, :integer
    field :position, :integer, default: 0

    belongs_to :gallery, Gallery, foreign_key: :lab_gallery_id

    timestamps(type: :utc_datetime)
  end
end
