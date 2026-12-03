defmodule CRCWeb.LabComponents do
  @moduledoc "Shared pieces of the La Vera Film House section (staff screens and the public tracking page)."
  use CRCWeb, :html

  alias CRC.Lab

  # Mexico abolished DST in 2022: Mexico City is a fixed UTC-6.
  @mx_offset_seconds -6 * 3600
  @months ~w(ene feb mar abr may jun jul ago sep oct nov dic)

  attr :status, :string, required: true
  attr :class, :any, default: nil

  def status_badge(assigns) do
    ~H"""
    <span class={["badge badge-md font-medium whitespace-nowrap", status_class(@status), @class]}>
      {Lab.status_label(@status)}
    </span>
    """
  end

  defp status_class("recibido"), do: "badge-warning"
  defp status_class(s) when s in ~w(recogido en_proceso), do: "badge-info"
  defp status_class("listo"), do: "badge-accent"
  defp status_class("devuelto"), do: "badge-success"
  defp status_class("entregado"), do: "badge-ghost"
  defp status_class("cancelado"), do: "badge-error badge-outline"
  defp status_class(_), do: "badge-ghost"

  @doc "`$180` for whole amounts, `$180.50` otherwise."
  def money(nil), do: "—"

  def money(%Decimal{} = d) do
    d = Decimal.round(d, 2)

    if Decimal.equal?(d, Decimal.round(d, 0)),
      do: "$" <> Decimal.to_string(Decimal.round(d, 0), :normal),
      else: "$" <> Decimal.to_string(d, :normal)
  end

  def money(n) when is_number(n), do: money(Decimal.new("#{n}"))

  @doc "`3 dic, 10:34` in Mexico City time."
  def local_time(%DateTime{} = dt) do
    l = DateTime.add(dt, @mx_offset_seconds, :second)
    "#{l.day} #{Enum.at(@months, l.month - 1)}, #{pad(l.hour)}:#{pad(l.minute)}"
  end

  def local_time(%NaiveDateTime{} = dt), do: dt |> DateTime.from_naive!("Etc/UTC") |> local_time()
  def local_time(_), do: "—"

  defp pad(n), do: n |> Integer.to_string() |> String.pad_leading(2, "0")

  @doc "Spanish relative age: `hace 5 min`, `hace 3 h`, `hace 2 d`."
  def time_ago(%DateTime{} = dt) do
    secs = DateTime.diff(DateTime.utc_now(), dt)

    cond do
      secs < 90 -> "justo ahora"
      secs < 3600 -> "hace #{div(secs, 60)} min"
      secs < 86_400 -> "hace #{div(secs, 3600)} h"
      true -> "hace #{div(secs, 86_400)} d"
    end
  end

  def time_ago(%NaiveDateTime{} = dt), do: dt |> DateTime.from_naive!("Etc/UTC") |> time_ago()

  def roll_count(rolls) do
    case length(rolls) do
      1 -> "1 rollo"
      n -> "#{n} rollos"
    end
  end

  def first_name(name) when is_binary(name), do: name |> String.split(" ", parts: 2) |> hd()
  def first_name(_), do: ""
end
