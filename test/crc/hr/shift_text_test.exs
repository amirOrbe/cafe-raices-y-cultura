defmodule CRC.HR.ShiftTextTest do
  use ExUnit.Case, async: true

  alias CRC.HR.ShiftText

  defp hours!(text) do
    {:ok, %{start_time: s, end_time: e}} = ShiftText.parse(text)
    {s, e}
  end

  describe "parse/1 — the admin's spreadsheet shorthand" do
    # Every value that appears in the admin's current spreadsheet.
    for {text, start, finish} <- [
          {"5 a 9", ~T[17:00:00], ~T[21:00:00]},
          {"9 a 3", ~T[09:00:00], ~T[15:00:00]},
          {"9 a 1", ~T[09:00:00], ~T[13:00:00]},
          {"9 a 9", ~T[09:00:00], ~T[21:00:00]},
          {"9 a 5", ~T[09:00:00], ~T[17:00:00]},
          {"3 a 9", ~T[15:00:00], ~T[21:00:00]},
          {"2 a 9", ~T[14:00:00], ~T[21:00:00]},
          {"10 a 2", ~T[10:00:00], ~T[14:00:00]},
          {"10 a 1", ~T[10:00:00], ~T[13:00:00]},
          {"7 a 2", ~T[07:00:00], ~T[14:00:00]},
          {"12 a 5", ~T[12:00:00], ~T[17:00:00]},
          {"8:30 a 2:30", ~T[08:30:00], ~T[14:30:00]},
          {"17 a 21", ~T[17:00:00], ~T[21:00:00]},
          {"5-9", ~T[17:00:00], ~T[21:00:00]},
          {"7pm a 9", ~T[19:00:00], ~T[21:00:00]},
          {"6am a 2", ~T[06:00:00], ~T[14:00:00]}
        ] do
      test "#{text} → #{start}–#{finish}" do
        assert hours!(unquote(text)) ==
                 {unquote(Macro.escape(start)), unquote(Macro.escape(finish))}
      end
    end

    test "day off words and blank" do
      for text <- ["", "  ", "Off", "off", "Descanso", "libre", "-", nil] do
        assert ShiftText.parse(text) == {:ok, :off}
      end
    end

    test "label only" do
      assert ShiftText.parse("Apoyo") == {:ok, %{label: "Apoyo", start_time: nil, end_time: nil}}

      assert ShiftText.parse("  Caffenol ") ==
               {:ok, %{label: "Caffenol", start_time: nil, end_time: nil}}
    end

    test "label with hours, either order" do
      assert ShiftText.parse("Caffenol 9 a 1") ==
               {:ok, %{label: "Caffenol", start_time: ~T[09:00:00], end_time: ~T[13:00:00]}}

      assert ShiftText.parse("5 a 9 (Apoyo)") ==
               {:ok, %{label: "Apoyo", start_time: ~T[17:00:00], end_time: ~T[21:00:00]}}
    end

    test "errors explain how to write it" do
      assert {:error, msg} = ShiftText.parse("5")
      assert msg =~ "5 a 9"
      assert {:error, _} = ShiftText.parse("25 a 9")
      assert {:error, msg} = ShiftText.parse("9pm a 2am")
      assert msg =~ "medianoche"
      assert {:error, _} = ShiftText.parse(String.duplicate("a", 31))
    end
  end

  describe "hours/2 and to_text/1" do
    test "writes the admin's short form" do
      assert ShiftText.hours(~T[17:00:00], ~T[21:00:00]) == "5 a 9"
      assert ShiftText.hours(~T[08:30:00], ~T[14:30:00]) == "8:30 a 2:30"
      assert ShiftText.hours(~T[09:00:00], ~T[21:00:00]) == "9 a 9"
    end

    test "falls back to 24h when the short form would read back differently" do
      assert ShiftText.hours(~T[19:00:00], ~T[21:00:00]) == "19 a 21"
      assert ShiftText.hours(~T[09:00:00], ~T[22:00:00]) == "9 a 22"
    end

    test "every half hour within café hours round-trips" do
      slots = for h <- 6..21, m <- [0, 30], do: Time.new!(h, m, 0)

      for s <- slots, e <- slots, Time.compare(e, s) == :gt do
        text = ShiftText.hours(s, e)
        assert text, "no format for #{s}–#{e}"
        assert hours!(text) == {s, e}, "#{text} did not round-trip to #{s}–#{e}"
      end
    end

    test "to_text joins label and hours" do
      assert ShiftText.to_text(%{
               label: "Caffenol",
               start_time: ~T[09:00:00],
               end_time: ~T[13:00:00]
             }) ==
               "Caffenol 9 a 1"

      assert ShiftText.to_text(%{label: "Apoyo", start_time: nil, end_time: nil}) == "Apoyo"
      assert ShiftText.to_text(nil) == ""
    end
  end

  test "format_minutes/1" do
    assert ShiftText.format_minutes(0) == "—"
    assert ShiftText.format_minutes(240) == "4 h"
    assert ShiftText.format_minutes(390) == "6.5 h"
  end
end
