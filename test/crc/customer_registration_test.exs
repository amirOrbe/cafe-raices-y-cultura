defmodule CRC.CustomerRegistrationTest do
  use CRC.DataCase, async: true

  import CRC.E2EFixtures, only: [create_customer: 1]

  alias CRC.{Accounts, CRM, Repo}
  alias CRC.Accounts.User
  alias CRC.CRM.Customer

  defp attrs(overrides \\ %{}) do
    Map.merge(
      %{
        "name" => "ana lópez",
        "email" => "Ana#{System.unique_integer([:positive])}@Test.com",
        "phone" => "55 1234 5678",
        "password" => "contraseña123"
      },
      overrides
    )
  end

  describe "register_customer/1" do
    test "creates an unconfirmed customer account, lowercase email, role forced to cliente" do
      a = attrs(%{"role" => "admin", "is_active" => "true"})
      assert {:ok, :sent} = Accounts.register_customer(a)

      user = Repo.get_by!(User, email: String.downcase(a["email"]))
      assert user.role == "cliente"
      assert user.stations == []
      assert is_nil(user.confirmed_at)
      assert user.name == "Ana López"
      refute user.password_hash == a["password"]
    end

    test "sends the confirmation link" do
      a = attrs()
      {:ok, :sent} = Accounts.register_customer(a)

      # The email goes out from a supervised task, so wait for it instead of asserting at once.
      assert_receive {:email, email}, 1_000
      assert email.subject =~ "Confirma tu correo"
      assert email.text_body =~ "/confirmar-email?token="
    end

    test "validates the form" do
      assert {:error, cs} =
               Accounts.register_customer(%{
                 "name" => "",
                 "email" => "nope",
                 "phone" => "123",
                 "password" => "corta"
               })

      errors = errors_on(cs)
      assert errors[:name]
      assert errors[:email]
      assert errors[:phone]
      assert errors[:password]
    end

    test "a taken email looks identical to the caller and emails the owner instead" do
      a = attrs()
      {:ok, :sent} = Accounts.register_customer(a)
      assert_receive {:email, %{subject: "Confirma tu correo · Café Raíces y Cultura"}}, 1_000

      assert {:ok, :sent} = Accounts.register_customer(%{a | "name" => "Otra Persona"})
      assert_receive {:email, %{subject: subject}}, 1_000
      assert subject =~ "Ya tienes una cuenta"

      assert Repo.aggregate(
               from(u in User, where: u.email == ^String.downcase(a["email"])),
               :count
             ) == 1
    end

    test "a taken email never leaks through a field error" do
      a = attrs()
      {:ok, :sent} = Accounts.register_customer(a)
      assert {:ok, :sent} = Accounts.register_customer(a)
    end
  end

  describe "confirmation and CRM link" do
    setup do
      a = attrs()
      {:ok, :sent} = Accounts.register_customer(a)
      %{user: Repo.get_by!(User, email: String.downcase(a["email"]))}
    end

    test "nothing is linked before the email is confirmed", %{user: user} do
      assert {:error, :unconfirmed} = CRM.customer_for_user(user)
      assert Repo.aggregate(Customer, :count) == 0
    end

    test "confirming creates the customer from the account data", %{user: user} do
      {:ok, confirmed} = Accounts.confirm_user_email(user)
      assert confirmed.confirmed_at

      assert {:ok, customer} = CRM.customer_for_user(confirmed)
      assert customer.user_id == user.id
      assert customer.email == user.email
      assert customer.phone == "55 1234 5678"
    end

    test "confirming adopts an existing counter customer with the same email", %{user: user} do
      existing = create_customer(%{name: "Ana (mostrador)", email: String.upcase(user.email)})
      {:ok, confirmed} = Accounts.confirm_user_email(user)

      assert {:ok, customer} = CRM.customer_for_user(confirmed)
      assert customer.id == existing.id
      assert Repo.get!(Customer, existing.id).user_id == user.id
    end

    test "a customer already linked to another account is not taken over", %{user: user} do
      other =
        Repo.insert!(%User{name: "X", email: "x@x.com", role: "cliente", password_hash: "h"})

      owned = create_customer(%{email: user.email})
      owned |> Ecto.Changeset.change(user_id: other.id) |> Repo.update!()

      {:ok, confirmed} = Accounts.confirm_user_email(user)
      assert {:ok, customer} = CRM.customer_for_user(confirmed)
      refute customer.id == owned.id
    end

    test "linking is idempotent", %{user: user} do
      {:ok, confirmed} = Accounts.confirm_user_email(user)
      {:ok, c1} = CRM.customer_for_user(confirmed)
      {:ok, c2} = CRM.customer_for_user(confirmed)
      assert c1.id == c2.id
      assert Repo.aggregate(Customer, :count) == 1
    end
  end

  describe "resend_confirmation/1" do
    test "refuses once confirmed" do
      {:ok, :sent} = Accounts.register_customer(attrs(%{"email" => "r@test.com"}))
      user = Repo.get_by!(User, email: "r@test.com")
      assert :ok = Accounts.resend_confirmation(user)
      {:ok, confirmed} = Accounts.confirm_user_email(user)
      assert {:error, :already_confirmed} = Accounts.resend_confirmation(confirmed)
    end
  end
end
