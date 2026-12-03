defmodule CRC.Accounts do
  @moduledoc """
  Context that manages system users.

  Only an administrator can create or change the status of other users.
  Authentication is done via email and password.
  """

  import Ecto.Query, warn: false

  alias CRC.Accounts.{User, EmployeeRecognition, UserEmail}
  alias CRC.{Mailer, Repo}

  # ---------------------------------------------------------------------------
  # Queries
  # ---------------------------------------------------------------------------

  @doc "Returns all users sorted alphabetically by name."
  @spec list_users() :: [User.t()]
  def list_users do
    User
    |> order_by(:name)
    |> Repo.all()
  end

  @doc "Returns all staff (admins + employees) who are active, sorted by days until next birthday."
  def list_staff_with_birthdays do
    today = Date.utc_today()

    User
    |> where([u], u.role in ["admin", "empleado"] and u.is_active == true)
    |> order_by([u], asc: u.name)
    |> Repo.all()
    |> Enum.map(fn user ->
      Map.put(user, :days_until_birthday, days_until_birthday(user.birthday, today))
    end)
    |> Enum.sort_by(fn user ->
      case user.days_until_birthday do
        nil -> 999
        d -> d
      end
    end)
  end

  @doc """
  Returns the number of days until the user's next birthday.
  Returns `nil` if no birthday is set, `0` if today is their birthday.
  """
  def days_until_birthday(nil, _today), do: nil

  def days_until_birthday(%Date{} = bday, %Date{} = today) do
    Enum.find_value([today.year, today.year + 1], fn year ->
      case Date.new(year, bday.month, bday.day) do
        {:ok, d} ->
          diff = Date.diff(d, today)
          if diff >= 0, do: diff

        {:error, _} ->
          nil
      end
    end)
  end

  @doc """
  Finds a user by email ignoring case and surrounding spaces (people type `Ana@Gmail.com`
  on a phone keyboard). Backed by a unique index on `lower(email)`, so at most one row matches.
  """
  @spec get_user_by_email(term()) :: User.t() | nil
  def get_user_by_email(email) when is_binary(email) do
    normalized = email |> String.trim() |> String.downcase()
    Repo.one(from u in User, where: fragment("lower(?)", u.email) == ^normalized)
  end

  def get_user_by_email(_), do: nil

  @doc "Gets a user by id. Returns `nil` if not found."
  @spec get_user(integer()) :: User.t() | nil
  def get_user(id), do: Repo.get(User, id)

  @doc "Gets a user by id. Raises `Ecto.NoResultsError` if not found."
  @spec get_user!(integer()) :: User.t()
  def get_user!(id), do: Repo.get!(User, id)

  # ---------------------------------------------------------------------------
  # User management — admin only
  # ---------------------------------------------------------------------------

  @doc """
  Creates a new user.

  Requires the caller to be an administrator; otherwise returns
  `{:error, :unauthorized}`.
  """
  @spec create_user(User.t(), map()) ::
          {:ok, User.t()} | {:error, :unauthorized} | {:error, Ecto.Changeset.t()}
  def create_user(%User{role: "admin"}, attrs) do
    result =
      %User{}
      |> User.changeset(attrs)
      |> Repo.insert()
      |> broadcast_user_change()

    case result do
      {:ok, user} ->
        Task.Supervisor.start_child(CRC.TaskSupervisor, fn -> deliver_welcome_email(user) end)
        {:ok, user}

      error ->
        error
    end
  end

  def create_user(%User{}, _attrs), do: {:error, :unauthorized}

  @doc """
  Updates an existing user's data.

  Requires the caller to be an administrator; otherwise returns
  `{:error, :unauthorized}`.
  """
  @spec update_user(User.t(), User.t(), map()) ::
          {:ok, User.t()} | {:error, :unauthorized} | {:error, Ecto.Changeset.t()}
  def update_user(%User{role: "admin"}, %User{} = user, attrs) do
    user
    |> User.changeset(attrs)
    |> Repo.update()
    |> broadcast_user_change()
  end

  def update_user(%User{}, _user, _attrs), do: {:error, :unauthorized}

  @doc """
  Updates a user's own profile (name and avatar only).
  No role, email, or station changes — those are admin-only.
  """
  @spec update_own_profile(User.t(), map()) :: {:ok, User.t()} | {:error, Ecto.Changeset.t()}
  def update_own_profile(%User{} = user, attrs) do
    user
    |> User.profile_changeset(attrs)
    |> Repo.update()
  end

  @doc """
  Updates a user's own password.
  The caller must have already verified the current password via `authenticate_user/2`
  before calling this function.
  """
  @spec update_own_password(User.t(), String.t()) ::
          {:ok, User.t()} | {:error, Ecto.Changeset.t()}
  def update_own_password(%User{} = user, new_password) do
    user
    |> User.password_changeset(%{"password" => new_password})
    |> Repo.update()
  end

  @doc """
  Permanently deletes a user from the database.

  Requires the caller to be an administrator and not the same user.
  Returns `{:error, :cannot_delete_self}` if the admin tries to delete themselves.
  Returns `{:error, :has_records}` if the user has FK-constrained records (orders, etc.).
  """
  @spec delete_user(User.t(), User.t()) ::
          {:ok, User.t()} | {:error, :unauthorized | :cannot_delete_self | :has_records}
  def delete_user(%User{role: "admin", id: admin_id}, %User{id: id}) when admin_id == id do
    {:error, :cannot_delete_self}
  end

  def delete_user(%User{role: "admin"}, %User{} = user) do
    case Repo.delete(user) do
      {:ok, deleted} ->
        Phoenix.PubSub.broadcast(CRC.PubSub, "admin:users", {:user_changed, deleted})
        {:ok, deleted}

      {:error, changeset} ->
        if Enum.any?(changeset.errors, fn {_, {_, opts}} ->
             Keyword.get(opts, :constraint) == :foreign
           end),
           do: {:error, :has_records},
           else: {:error, changeset}
    end
  end

  def delete_user(%User{}, _user), do: {:error, :unauthorized}

  @doc """
  Deactivates a user (is_active = false).

  Requires the caller to be an administrator and not the same user.
  """
  @spec deactivate_user(User.t(), User.t()) ::
          {:ok, User.t()}
          | {:error, :unauthorized}
          | {:error, :cannot_deactivate_self}
          | {:error, Ecto.Changeset.t()}
  def deactivate_user(%User{role: "admin", id: admin_id}, %User{id: id})
      when admin_id == id do
    {:error, :cannot_deactivate_self}
  end

  def deactivate_user(%User{role: "admin"}, %User{} = user) do
    user
    |> User.status_changeset(%{is_active: false})
    |> Repo.update()
    |> broadcast_user_change()
  end

  def deactivate_user(%User{}, _user), do: {:error, :unauthorized}

  @doc """
  Activates a previously deactivated user (is_active = true).

  Requires the caller to be an administrator.
  """
  @spec activate_user(User.t(), User.t()) ::
          {:ok, User.t()} | {:error, :unauthorized} | {:error, Ecto.Changeset.t()}
  def activate_user(%User{role: "admin"}, %User{} = user) do
    user
    |> User.status_changeset(%{is_active: true})
    |> Repo.update()
    |> broadcast_user_change()
  end

  def activate_user(%User{}, _user), do: {:error, :unauthorized}

  @doc """
  Marks a user's email address as confirmed.

  Called from the email-confirmation LiveView when the signed token is valid.
  Returns `{:ok, user}` or `{:error, changeset}`.
  """
  @spec confirm_user_email(User.t()) :: {:ok, User.t()} | {:error, Ecto.Changeset.t()}
  def confirm_user_email(%User{} = user) do
    with {:ok, confirmed} <- user |> User.confirm_changeset() |> Repo.update() do
      # A customer account becomes "theirs" in the CRM only once the email is proven.
      if confirmed.role == "cliente", do: CRC.CRM.customer_for_user(confirmed)
      {:ok, confirmed}
    end
  end

  @doc """
  Self-service sign-up for customers. Returns `{:ok, :sent}` or `{:error, changeset}`.

  The answer never reveals whether an email already has an account: for a taken email
  the owner gets a "you already have an account" message instead of a second confirmation,
  and the caller sees the same success.
  """
  @spec register_customer(map()) :: {:ok, :sent} | {:error, Ecto.Changeset.t()}
  def register_customer(attrs) do
    case %User{} |> User.registration_changeset(attrs) |> Repo.insert() do
      {:ok, user} ->
        send_if_under_limit(user.email, fn ->
          deliver_customer_email(
            user,
            &CRC.CustomerEmail.confirm_account/2,
            build_confirmation_url(user)
          )
        end)

        {:ok, :sent}

      {:error, %Ecto.Changeset{errors: errors} = changeset} ->
        if Keyword.has_key?(errors, :email) and email_taken_only?(changeset) do
          notify_existing_account(changeset)
          {:ok, :sent}
        else
          {:error, changeset}
        end
    end
  end

  defp email_taken_only?(%Ecto.Changeset{errors: errors}),
    do:
      Enum.all?(errors, fn {field, {_msg, meta}} ->
        field == :email and meta[:constraint] == :unique
      end)

  defp notify_existing_account(changeset) do
    email = Ecto.Changeset.get_field(changeset, :email)

    case get_user_by_email(email) do
      %User{is_active: true, role: "cliente"} = user ->
        send_if_under_limit(user.email, fn ->
          deliver_customer_email(
            user,
            &CRC.CustomerEmail.already_registered/2,
            "#{CRCWeb.Endpoint.url()}/iniciar-sesion"
          )
        end)

      _ ->
        :ok
    end
  end

  @doc "Re-sends the confirmation link to an unconfirmed customer. Callers must rate-limit."
  @spec resend_confirmation(User.t()) :: :ok | {:error, :already_confirmed}
  def resend_confirmation(%User{confirmed_at: %DateTime{}}), do: {:error, :already_confirmed}

  def resend_confirmation(%User{} = user) do
    Task.Supervisor.start_child(CRC.TaskSupervisor, fn ->
      deliver_customer_email(
        user,
        &CRC.CustomerEmail.confirm_account/2,
        build_confirmation_url(user)
      )
    end)

    :ok
  end

  # At most 3 sign-up emails per address per hour, so the public form cannot be used to
  # flood someone's inbox. Over the limit nothing is sent and the caller sees no difference.
  defp send_if_under_limit(email, fun) do
    key = {:signup_email, email |> String.trim() |> String.downcase()}

    if CRC.RateLimiter.hit(key, 3, :timer.hours(1)) == :ok do
      Task.Supervisor.start_child(CRC.TaskSupervisor, fun)
    end

    :ok
  end

  defp deliver_customer_email(user, builder, url) do
    case user |> builder.(url) |> Mailer.deliver() do
      {:ok, _} ->
        :ok

      {:error, reason} ->
        require Logger
        Logger.error("Customer email to #{user.email} failed: #{inspect(reason)}")
    end
  end

  # ---------------------------------------------------------------------------
  # Employee recognitions
  # ---------------------------------------------------------------------------

  @doc """
  Awards a recognition to an employee.

  `kind` must be one of: "top_sales", "top_speed", "custom".
  `period_date` anchors the recognition to a specific day (usually today).
  Returns `{:error, :unauthorized}` if the caller is not an admin.
  """
  @spec give_recognition(User.t(), map()) ::
          {:ok, EmployeeRecognition.t()} | {:error, :unauthorized} | {:error, Ecto.Changeset.t()}
  def give_recognition(%User{role: "admin"} = admin, attrs) do
    %EmployeeRecognition{}
    |> EmployeeRecognition.changeset(Map.put(attrs, :given_by_id, admin.id))
    |> Repo.insert()
  end

  def give_recognition(%User{}, _attrs), do: {:error, :unauthorized}

  @doc "Returns all recognitions for a given period_date, preloading user and given_by."
  @spec list_recognitions_for_period(Date.t()) :: [EmployeeRecognition.t()]
  def list_recognitions_for_period(date) do
    EmployeeRecognition
    |> where(period_date: ^date)
    |> order_by(desc: :inserted_at)
    |> preload([:user, :given_by])
    |> Repo.all()
  end

  @doc "Returns recent recognitions for a specific user (last 30 days), newest first."
  @spec list_recognitions_for_user(integer()) :: [EmployeeRecognition.t()]
  def list_recognitions_for_user(user_id) do
    since = Date.add(Date.utc_today(), -30)

    EmployeeRecognition
    |> where(user_id: ^user_id)
    |> where([r], r.period_date >= ^since)
    |> order_by(desc: :inserted_at)
    |> preload(:given_by)
    |> Repo.all()
  end

  # ---------------------------------------------------------------------------
  # Authentication
  # ---------------------------------------------------------------------------

  @doc """
  Looks up a user by email and sends a password-reset email if found and active.
  Always returns `:ok` to avoid revealing whether the email exists.
  """
  @spec request_password_reset(String.t()) :: :ok
  def request_password_reset(email) do
    case get_user_by_email(email) do
      %User{is_active: true} = user ->
        Task.Supervisor.start_child(CRC.TaskSupervisor, fn ->
          deliver_password_reset_email(user)
        end)

      _ ->
        :ok
    end

    :ok
  end

  @doc """
  Resets the password for the user identified by a signed reset token.
  Tokens are valid for 1 hour. Returns `{:ok, user}` or `{:error, reason}`.
  """
  @spec reset_password_by_token(String.t(), String.t()) ::
          {:ok, User.t()} | {:error, :invalid_token | Ecto.Changeset.t()}
  def reset_password_by_token(token, new_password) do
    case Phoenix.Token.verify(CRCWeb.Endpoint, "password_reset", token, max_age: 3600) do
      {:ok, user_id} ->
        case get_user(user_id) do
          %User{} = user ->
            user
            |> User.password_changeset(%{"password" => new_password})
            |> Repo.update()

          nil ->
            {:error, :invalid_token}
        end

      {:error, _} ->
        {:error, :invalid_token}
    end
  end

  @doc """
  Authenticates a user by email and password.

  Returns:
  - `{:ok, user}` if credentials are valid and the user is active.
  - `{:error, :inactive_user}` if the account is deactivated.
  - `{:error, :invalid_credentials}` if email or password do not match.

  Always runs hash verification to prevent timing attacks.
  """
  @spec authenticate_user(String.t(), String.t()) ::
          {:ok, User.t()} | {:error, :invalid_credentials | :inactive_user}
  def authenticate_user(email, password) do
    user = get_user_by_email(email)
    do_authenticate(user, password)
  end

  # ---------------------------------------------------------------------------
  # Private helpers
  # ---------------------------------------------------------------------------

  defp build_password_reset_url(user) do
    token = Phoenix.Token.sign(CRCWeb.Endpoint, "password_reset", user.id)
    "#{CRCWeb.Endpoint.url()}/recuperar-contrasena/#{token}"
  end

  defp deliver_password_reset_email(user) do
    url = build_password_reset_url(user)

    user
    |> UserEmail.password_reset(url)
    |> Mailer.deliver()
    |> case do
      {:ok, _} ->
        :ok

      {:error, reason} ->
        require Logger

        Logger.error(
          "Failed to deliver password reset email to #{user.email}: #{inspect(reason)}"
        )
    end
  end

  defp broadcast_user_change({:ok, user} = result) do
    Phoenix.PubSub.broadcast(CRC.PubSub, "admin:users", {:user_changed, user})
    result
  end

  defp broadcast_user_change(error), do: error

  # Builds a signed, 7-day confirmation URL for the given user.
  defp build_confirmation_url(user) do
    token = Phoenix.Token.sign(CRCWeb.Endpoint, "email_confirm", user.id)
    "#{CRCWeb.Endpoint.url()}/confirmar-email?token=#{token}"
  end

  # Sends the welcome/confirmation email. Runs inside a Task so it never
  # blocks the caller. Delivery errors are logged but do not surface to the UI.
  defp deliver_welcome_email(user) do
    url = build_confirmation_url(user)

    user
    |> UserEmail.welcome_confirmation(url)
    |> Mailer.deliver()
    |> case do
      {:ok, _} ->
        :ok

      {:error, reason} ->
        require Logger
        Logger.error("Failed to deliver welcome email to #{user.email}: #{inspect(reason)}")
    end
  end

  defp do_authenticate(nil, _password) do
    # Prevents timing attacks: always runs a dummy verification
    Bcrypt.no_user_verify()
    {:error, :invalid_credentials}
  end

  defp do_authenticate(%User{is_active: false}, _password) do
    {:error, :inactive_user}
  end

  defp do_authenticate(%User{password_hash: hash} = user, password) do
    if Bcrypt.verify_pass(password, hash) do
      {:ok, user}
    else
      {:error, :invalid_credentials}
    end
  end
end
