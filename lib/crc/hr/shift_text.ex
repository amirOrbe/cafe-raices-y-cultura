defmodule CRC.HR.ShiftText do
  @moduledoc """
  Parses and formats the shorthand the admin uses in the schedule grid,
  the same way they wrote it in their spreadsheet:

      "5 a 9"           → 17:00–21:00
      "9 a 9"           → 09:00–21:00
      "10 a 2"          → 10:00–14:00
      "Apoyo"           → label only (no hours, not checked for attendance)
      "Caffenol 9 a 1"  → label + 09:00–13:00
      "Off" / ""        → day off

  ## Morning or afternoon?

  Hours are written without am/pm, so they're resolved against how the café
  actually runs (opens ~7–9, closes 21):

    * a start hour from 1 to 6 is afternoon (`"5 a 9"` starts at 17:00);
      7 to 12 is morning; 13–23 is taken as 24-hour time.
    * an end hour that would fall at or before the start moves to the
      afternoon (`"9 a 5"` ends at 17:00).
    * an explicit `am` / `pm` (`"7pm a 9"`) always wins.

  Overnight shifts (ending after midnight) are not supported.
  """

  @type parsed :: %{label: String.t() | nil, start_time: Time.t() | nil, end_time: Time.t() | nil}

  @off_words ~w(off descanso libre - — –)

  @range ~r/(?<h1>\d{1,2})(?:[:.](?<m1>\d{2}))?\s*(?<p1>[ap]\.?\s?m\.?)?\s*(?:al|a|-|–|—)\s*(?<h2>\d{1,2})(?:[:.](?<m2>\d{2}))?\s*(?<p2>[ap]\.?\s?m\.?)?/iu

  @format_hint "Escríbelo como «5 a 9», «Apoyo» u «Off»."

  @doc """
  Parses a cell's text.

  Returns `{:ok, :off}` for a day off, `{:ok, parsed}` for hours and/or a
  label, or `{:error, message}` with a Spanish message for the admin.
  """
  @spec parse(String.t() | nil) :: {:ok, :off | parsed()} | {:error, String.t()}
  def parse(nil), do: {:ok, :off}

  def parse(text) when is_binary(text) do
    text = text |> String.trim() |> String.replace(~r/\s+/u, " ")

    cond do
      text == "" or String.downcase(text) in @off_words ->
        {:ok, :off}

      match = Regex.run(@range, text, return: :index) ->
        [{pos, len} | _] = match
        range_text = binary_part(text, pos, len)

        label =
          clean_label(
            binary_part(text, 0, pos) <>
              " " <> binary_part(text, pos + len, byte_size(text) - pos - len)
          )

        with {:ok, start_time, end_time} <- parse_range(range_text),
             :ok <- validate_label(label) do
          {:ok, %{label: label, start_time: start_time, end_time: end_time}}
        end

      String.match?(text, ~r/\d/u) ->
        {:error, "No entendí el horario. " <> @format_hint}

      true ->
        label = clean_label(text)

        with :ok <- validate_label(label) do
          {:ok, %{label: label, start_time: nil, end_time: nil}}
        end
    end
  end

  @doc """
  The hours as the admin would write them (`"5 a 9"`, `"8:30 a 2:30"`).

  Falls back to 24-hour notation (`"19 a 21"`) whenever the short form would
  be read back as different times, so formatting then parsing is lossless.
  """
  @spec hours(Time.t() | nil, Time.t() | nil) :: String.t() | nil
  def hours(nil, _), do: nil
  def hours(_, nil), do: nil

  def hours(%Time{} = start_time, %Time{} = end_time) do
    [
      "#{clock12(start_time)} a #{clock12(end_time)}",
      "#{clock24(start_time)} a #{clock24(end_time)}",
      "#{clock12(start_time)}#{meridiem(start_time)} a #{clock12(end_time)}#{meridiem(end_time)}"
    ]
    |> Enum.find(fn candidate ->
      match?({:ok, ^start_time, ^end_time}, parse_range(candidate))
    end)
  end

  @doc "Full editable text for a schedule entry (`\"Caffenol 9 a 1\"`), or `\"\"` for nil."
  @spec to_text(map() | nil) :: String.t()
  def to_text(nil), do: ""

  def to_text(%{label: label, start_time: start_time, end_time: end_time}) do
    [label, hours(start_time, end_time)]
    |> Enum.reject(&(&1 in [nil, ""]))
    |> Enum.join(" ")
  end

  @doc "Shift length in minutes; 0 for label-only entries."
  @spec minutes(map() | nil) :: non_neg_integer()
  def minutes(%{start_time: %Time{} = s, end_time: %Time{} = e}), do: div(Time.diff(e, s), 60)
  def minutes(_), do: 0

  @doc "Minutes as a compact Spanish duration: `\"4 h\"`, `\"6.5 h\"`, `\"—\"` for 0."
  @spec format_minutes(non_neg_integer()) :: String.t()
  def format_minutes(0), do: "—"

  def format_minutes(minutes) do
    hours = minutes / 60

    if hours == trunc(hours),
      do: "#{trunc(hours)} h",
      else: "#{:erlang.float_to_binary(hours, decimals: 1)} h"
  end

  # ---------------------------------------------------------------------------
  # Private
  # ---------------------------------------------------------------------------

  defp parse_range(text) do
    case Regex.named_captures(@range, text) do
      nil ->
        {:error, "No entendí el horario. " <> @format_hint}

      caps ->
        with {:ok, h1, m1} <- clock(caps["h1"], caps["m1"]),
             {:ok, h2, m2} <- clock(caps["h2"], caps["m2"]) do
          start_min = resolve_start(h1, meridiem_of(caps["p1"])) * 60 + m1
          end_min = resolve_end(h2, m2, meridiem_of(caps["p2"]), start_min)

          if end_min <= start_min or end_min >= 24 * 60 do
            {:error, "La salida debe ser después de la entrada (sin pasar de medianoche)."}
          else
            {:ok, to_time(start_min), to_time(end_min)}
          end
        end
    end
  end

  defp clock(h, m) do
    hour = String.to_integer(h)
    minute = if m in [nil, ""], do: 0, else: String.to_integer(m)

    if hour <= 23 and minute <= 59,
      do: {:ok, hour, minute},
      else: {:error, "Esa hora no existe. " <> @format_hint}
  end

  defp meridiem_of(nil), do: nil
  defp meridiem_of(""), do: nil

  defp meridiem_of(str),
    do: if(String.starts_with?(String.downcase(str), "p"), do: :pm, else: :am)

  # 12-hour hours with explicit am/pm.
  defp resolve_start(hour, :am) when hour <= 12, do: rem(hour, 12)
  defp resolve_start(hour, :pm) when hour <= 12, do: rem(hour, 12) + 12
  # Café convention: 1–6 without am/pm means afternoon.
  defp resolve_start(hour, nil) when hour in 1..6, do: hour + 12
  defp resolve_start(hour, _), do: hour

  defp resolve_end(hour, minute, :am, _start) when hour <= 12, do: rem(hour, 12) * 60 + minute

  defp resolve_end(hour, minute, :pm, _start) when hour <= 12,
    do: (rem(hour, 12) + 12) * 60 + minute

  defp resolve_end(hour, minute, nil, start_min) when hour in 1..11 do
    if hour * 60 + minute <= start_min, do: (hour + 12) * 60 + minute, else: hour * 60 + minute
  end

  defp resolve_end(hour, minute, _, _start), do: hour * 60 + minute

  defp to_time(minutes), do: Time.new!(div(minutes, 60), rem(minutes, 60), 0)

  defp clock12(%Time{hour: h, minute: m}) do
    hour = if rem(h, 12) == 0, do: 12, else: rem(h, 12)
    with_minutes(hour, m)
  end

  defp clock24(%Time{hour: h, minute: m}), do: with_minutes(h, m)

  defp with_minutes(hour, 0), do: Integer.to_string(hour)
  defp with_minutes(hour, m), do: "#{hour}:#{String.pad_leading(Integer.to_string(m), 2, "0")}"

  defp meridiem(%Time{hour: h}) when h < 12, do: "am"
  defp meridiem(_), do: "pm"

  defp clean_label(text) do
    text
    |> String.replace(~r/[·•,;:()\[\]\/]+/u, " ")
    |> String.replace(~r/\s+/u, " ")
    |> String.trim()
    |> String.trim("-")
    |> String.trim()
    |> case do
      "" -> nil
      label -> label
    end
  end

  defp validate_label(nil), do: :ok

  defp validate_label(label) do
    if String.length(label) <= 30,
      do: :ok,
      else: {:error, "La etiqueta es muy larga (máximo 30 letras)."}
  end
end
