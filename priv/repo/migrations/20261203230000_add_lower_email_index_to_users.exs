defmodule CRC.Repo.Migrations.AddLowerEmailIndexToUsers do
  use Ecto.Migration

  # Logins and sign-ups compare emails ignoring case; this keeps two accounts from differing
  # only by capitals (which would make a login lookup ambiguous). It fails, by design, if the
  # table already holds such a pair: check first with
  #   SELECT lower(email), count(*) FROM users GROUP BY 1 HAVING count(*) > 1;
  def change do
    create unique_index(:users, ["lower(email)"], name: :users_lower_email_index)
  end
end
