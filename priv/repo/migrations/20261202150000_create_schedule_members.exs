defmodule CRC.Repo.Migrations.CreateScheduleMembers do
  use Ecto.Migration

  # The schedule grid gets its own roster instead of listing every active user.
  # A member is either linked to an app account (user_id) or just a name, for
  # support staff who don't have an account. Work schedules now belong to a
  # member; linked members keep feeding attendance through their user_id.
  def up do
    create table(:schedule_members) do
      add :user_id, references(:users, on_delete: :delete_all)
      add :name, :string

      timestamps(type: :utc_datetime)
    end

    create unique_index(:schedule_members, [:user_id], where: "user_id IS NOT NULL")

    create constraint(:schedule_members, :schedule_members_user_or_name,
             check: "user_id IS NOT NULL OR (name IS NOT NULL AND name <> '')"
           )

    alter table(:work_schedules) do
      add :member_id, references(:schedule_members, on_delete: :delete_all)
    end

    flush()

    # Everyone who already has shifts joins the roster, so nothing disappears.
    execute """
    INSERT INTO schedule_members (user_id, inserted_at, updated_at)
    SELECT DISTINCT user_id, NOW(), NOW() FROM work_schedules
    """

    execute """
    UPDATE work_schedules ws SET member_id = m.id
    FROM schedule_members m WHERE m.user_id = ws.user_id
    """

    drop unique_index(:work_schedules, [:user_id, :day_of_week])
    drop index(:work_schedules, [:user_id])

    alter table(:work_schedules) do
      modify :member_id, :bigint, null: false
      remove :user_id
    end

    create unique_index(:work_schedules, [:member_id, :day_of_week])
  end

  def down do
    alter table(:work_schedules) do
      add :user_id, references(:users, on_delete: :delete_all)
    end

    flush()

    execute """
    UPDATE work_schedules ws SET user_id = m.user_id
    FROM schedule_members m WHERE m.id = ws.member_id
    """

    # Name-only members have no user to fall back to.
    execute "DELETE FROM work_schedules WHERE user_id IS NULL"

    drop unique_index(:work_schedules, [:member_id, :day_of_week])

    alter table(:work_schedules) do
      modify :user_id, :bigint, null: false
      remove :member_id
    end

    create index(:work_schedules, [:user_id])
    create unique_index(:work_schedules, [:user_id, :day_of_week])

    drop table(:schedule_members)
  end
end
