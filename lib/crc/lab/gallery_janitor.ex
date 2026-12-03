defmodule CRC.Lab.GalleryJanitor do
  @moduledoc """
  Periodic housekeeping for lab photo galleries: reminds customers three days before
  their link expires and deletes expired files. All the logic lives in
  `CRC.Lab.Galleries.run_maintenance/1`; this process only schedules it.

  It is a convenience, not the authority: whether a link works is decided at read
  time from `expires_at`, so a late or failed run never keeps a gallery open.
  Runs shortly after boot (a deploy or restart must not skip a day) and then hourly.
  Errors are logged and the next run is always rescheduled.
  """
  use GenServer

  require Logger

  @boot_delay :timer.minutes(2)
  @interval :timer.hours(1)

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @impl true
  def init(opts) do
    schedule(Keyword.get(opts, :boot_delay, @boot_delay))
    {:ok, %{interval: Keyword.get(opts, :interval, @interval)}}
  end

  @impl true
  def handle_info(:run, state) do
    run()
    schedule(state.interval)
    {:noreply, state}
  end

  defp run do
    result = CRC.Lab.Galleries.run_maintenance()

    if result.purged > 0 or result.reminded > 0,
      do: Logger.info("Lab galleries: purged=#{result.purged} reminded=#{result.reminded}")
  rescue
    e ->
      Logger.error(
        "Lab gallery maintenance failed: " <> Exception.format(:error, e, __STACKTRACE__)
      )
  catch
    kind, reason -> Logger.error("Lab gallery maintenance failed: #{inspect({kind, reason})}")
  end

  defp schedule(ms), do: Process.send_after(self(), :run, ms)
end
