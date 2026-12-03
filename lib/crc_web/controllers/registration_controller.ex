defmodule CRCWeb.RegistrationController do
  @moduledoc "Customer sign-up. The answer is the same whether or not the email already has an account."
  use CRCWeb, :controller

  alias CRC.Accounts
  alias CRC.Accounts.User
  alias CRCWeb.RegistrationThrottle

  def new(conn, _params), do: render(conn, :new, changeset: blank(), error: nil)

  def create(conn, %{"user" => params}) do
    with :ok <- RegistrationThrottle.reserve(conn),
         :ok <- check_honeypot(params),
         {:ok, :sent} <-
           Accounts.register_customer(Map.take(params, ~w(name email phone password))) do
      sent_redirect(conn, params["email"])
    else
      :error ->
        conn
        |> put_status(429)
        |> render(:new, changeset: blank(params), error: RegistrationThrottle.message())

      :bot ->
        # Pretend it worked: bots get nothing to learn from.
        sent_redirect(conn, params["email"])

      {:error, %Ecto.Changeset{} = changeset} ->
        conn
        |> put_status(422)
        |> render(:new, changeset: %{changeset | action: :insert}, error: nil)
    end
  end

  def create(conn, _params), do: render(conn, :new, changeset: blank(), error: nil)

  @doc "The \"check your email\" page. A reload shows it again instead of re-submitting the form."
  def sent(conn, _params) do
    case Phoenix.Flash.get(conn.assigns.flash, :registered_email) do
      nil -> redirect(conn, to: ~p"/registro")
      email -> render(conn, :sent, email: email)
    end
  end

  # Redirect after POST, so refreshing the confirmation page cannot sign the person up twice.
  defp sent_redirect(conn, email) do
    conn |> put_flash(:registered_email, email) |> redirect(to: ~p"/registro/enviado")
  end

  defp check_honeypot(%{"website" => value}) when value not in [nil, ""], do: :bot
  defp check_honeypot(_), do: :ok

  defp blank(params \\ %{}),
    do: User.registration_changeset(%User{}, Map.take(params, ~w(name email phone)))
end
