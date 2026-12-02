defmodule CRC.Repo.Migrations.AddLabelToWorkSchedules do
  use Ecto.Migration

  # A schedule cell can now be a free-text label ("Apoyo", "Caffenol") with or
  # without hours. Hours stay paired: both set (counts for attendance) or both nil.
  def change do
    alter table(:work_schedules) do
      add :label, :string
      modify :start_time, :time, null: true, from: {:time, null: false}
      modify :end_time, :time, null: true, from: {:time, null: false}
    end

    create constraint(:work_schedules, :work_schedules_label_or_hours,
             check:
               "(start_time IS NULL) = (end_time IS NULL) AND (start_time IS NOT NULL OR label IS NOT NULL)"
           )
  end
end
