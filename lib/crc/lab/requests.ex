defmodule CRC.Lab.Requests do
  @moduledoc """
  Home-pickup requests from customer accounts, reviewed by the lab owner.

  Rules:
    * Only an active customer account with a **confirmed email** may ask.
    * At most #{3} open requests per customer, #{10} rolls per request.
    * Only lab managers (lab owner / admin) accept, reject or register the pickup.
    * Accepting schedules the visit; the bag (LV-XXXX, status `recogido`) is created by
      `register_pickup/2`, when the rolls are really in Miguel's hands.
  """
  import Ecto.Query, warn: false

  alias CRC.{CRM, Lab, Repo}
  alias CRC.Accounts.User
  alias CRC.Lab.{Notifier, Request}

  @max_open 3
  @max_rolls 10
  @topic "lab_requests"

  def subscribe, do: Phoenix.PubSub.subscribe(CRC.PubSub, @topic)

  # ---------------------------------------------------------------------------
  # Customer side
  # ---------------------------------------------------------------------------

  @doc """
  Creates a request for the signed-in customer. `attrs`: `"pickup_address"`,
  `"preferred_window"`, `"notes"`, `"rolls"` (list of maps with `"format"`, `"service_id"`,
  optional `"film_label"` and `"extra_ids"`).
  Returns `{:ok, request}`, `{:error, :unconfirmed | :forbidden | :too_many_open}` or
  `{:error, changeset}`.
  """
  def create(%User{role: "cliente", is_active: true} = user, attrs) do
    with {:ok, customer} <- CRM.customer_for_user(user),
         :ok <- check_open_limit(customer.id),
         {:ok, rolls} <- clean_rolls(attrs["rolls"] || attrs[:rolls]) do
      changeset = changeset(%Request{customer_id: customer.id, rolls: rolls}, attrs)

      case Repo.insert(changeset) do
        {:ok, request} ->
          Notifier.notify_request(request.id, :new)
          broadcast(request.id)
          {:ok, request}

        {:error, changeset} ->
          {:error, changeset}
      end
    else
      {:error, :rolls, message} ->
        {:error,
         %Request{}
         |> changeset(attrs)
         |> Ecto.Changeset.add_error(:rolls, message)
         |> Map.put(:action, :insert)}

      {:error, _} = error ->
        error
    end
  end

  def create(_user, _attrs), do: {:error, :forbidden}

  defp changeset(request, attrs) do
    request
    |> Ecto.Changeset.cast(attrs, [:pickup_address, :preferred_window, :notes])
    |> Ecto.Changeset.update_change(:pickup_address, &String.trim/1)
    |> Ecto.Changeset.validate_required([:pickup_address],
      message: "indica dónde pasamos por ellos"
    )
    |> Ecto.Changeset.validate_length(:pickup_address,
      min: 8,
      max: 300,
      message: "escribe la dirección completa (calle, número y colonia)"
    )
    |> Ecto.Changeset.validate_length(:preferred_window,
      max: 100,
      message: "máximo 100 caracteres"
    )
    |> Ecto.Changeset.validate_length(:notes, max: 500, message: "máximo 500 caracteres")
  end

  # Validates every roll against the live catalog (customers can only pick plain services).
  defp clean_rolls(rolls) when is_list(rolls) and rolls != [] and length(rolls) <= @max_rolls do
    services = Lab.services_by_id()

    rolls
    |> Enum.reduce_while({:ok, []}, fn roll, {:ok, acc} ->
      roll = Map.new(roll, fn {k, v} -> {to_string(k), v} end)
      service = Map.get(services, to_int(roll["service_id"]))

      cond do
        is_nil(service) or service.kind != "service" or service.needs_quote ->
          {:halt, {:error, :rolls, "elige el servicio de cada rollo"}}

        roll["format"] not in Lab.Roll.formats() ->
          {:halt, {:error, :rolls, "elige el formato de cada rollo"}}

        true ->
          extra_ids =
            roll["extra_ids"] |> List.wrap() |> Enum.map(&to_int/1) |> Enum.reject(&is_nil/1)

          case Lab.price_roll(%{"service_id" => service.id, "extra_ids" => extra_ids}, services) do
            {:ok, _} ->
              {:cont,
               {:ok,
                [
                  %{
                    "format" => roll["format"],
                    "service_id" => service.id,
                    "film_label" => blank_to_nil(roll["film_label"], 60),
                    "extra_ids" => extra_ids
                  }
                  | acc
                ]}}

            {:error, message} ->
              {:halt, {:error, :rolls, message}}
          end
      end
    end)
    |> case do
      {:ok, list} -> {:ok, Enum.reverse(list)}
      error -> error
    end
  end

  defp clean_rolls(_), do: {:error, :rolls, "agrega entre 1 y #{@max_rolls} rollos"}

  defp check_open_limit(customer_id) do
    open =
      Repo.aggregate(
        from(r in Request,
          where: r.customer_id == ^customer_id and r.status in ^Request.open_statuses()
        ),
        :count
      )

    if open >= @max_open, do: {:error, :too_many_open}, else: :ok
  end

  @doc "The customer's bags, newest first (the page shows status and the tracking link)."
  def orders_for_customer(customer_id) do
    Repo.all(
      from o in CRC.Lab.Order,
        where: o.customer_id == ^customer_id,
        order_by: [desc: o.id],
        limit: 50,
        preload: [:rolls]
    )
  end

  def list_for_customer(customer_id) do
    Repo.all(from r in Request, where: r.customer_id == ^customer_id, order_by: [desc: r.id])
  end

  @doc "The customer cancels their own request while it is not yet collected."
  def cancel(%User{} = user, request_id) do
    with {:ok, customer} <- CRM.customer_for_user(user),
         {1, _} <-
           from(r in Request,
             where:
               r.id == ^request_id and r.customer_id == ^customer.id and
                 r.status in ["solicitada", "aceptada"]
           )
           |> Repo.update_all(set: [status: "cancelada", updated_at: now()]) do
      broadcast(request_id)
      :ok
    else
      _ -> {:error, :not_cancellable}
    end
  end

  # ---------------------------------------------------------------------------
  # Lab side
  # ---------------------------------------------------------------------------

  def get!(id), do: Repo.get!(Request, id) |> Repo.preload([:customer, :lab_order])

  @doc "Requests for the lab board: pending first, then scheduled; newest closed ones last."
  def list_for_lab do
    Request
    |> order_by([r],
      asc:
        fragment(
          "CASE ? WHEN 'solicitada' THEN 0 WHEN 'aceptada' THEN 1 WHEN 'recogiendo' THEN 1 ELSE 2 END",
          r.status
        ),
      asc: r.scheduled_on,
      desc: r.id
    )
    |> limit(100)
    |> Repo.all()
    |> Repo.preload(:customer)
  end

  def count_pending,
    do: Repo.aggregate(from(r in Request, where: r.status == "solicitada"), :count)

  @doc "Accepts and schedules the pickup. `attrs`: `\"scheduled_on\"` (today or later), `\"response_note\"`."
  def accept(%User{} = user, request_id, attrs) do
    with :ok <- authorize(user),
         {:ok, date} <- parse_date(attrs["scheduled_on"] || attrs[:scheduled_on]),
         {1, _} <-
           decide(request_id, "solicitada", "aceptada", user,
             scheduled_on: date,
             response_note: blank_to_nil(attrs["response_note"], 500)
           ) do
      Notifier.notify_request(request_id, :accepted)
      broadcast(request_id)
      :ok
    else
      {:error, _} = error -> error
      _ -> {:error, :not_pending}
    end
  end

  def reject(%User{} = user, request_id, attrs) do
    with :ok <- authorize(user),
         {1, _} <-
           decide(request_id, "solicitada", "rechazada", user,
             response_note: blank_to_nil(attrs["response_note"], 500)
           ) do
      Notifier.notify_request(request_id, :rejected)
      broadcast(request_id)
      :ok
    else
      {:error, _} = error -> error
      _ -> {:error, :not_pending}
    end
  end

  @doc """
  The rolls are in hand: creates the real bag (`recogido`, with its LV code) and closes the request.
  The request is claimed first, so double taps or two devices create only one bag.
  """
  def register_pickup(%User{} = user, request_id) do
    with :ok <- authorize(user),
         {1, _} <-
           from(r in Request, where: r.id == ^request_id and r.status == "aceptada")
           |> Repo.update_all(set: [status: "recogiendo", updated_at: now()]) do
      request = get!(request_id)

      order_attrs = %{
        "customer_id" => request.customer_id,
        "origin" => "domicilio",
        "pickup_address" => request.pickup_address,
        "notes" => request.notes
      }

      case safe_create_order(user, order_attrs, request.rolls) do
        {:ok, order} ->
          from(r in Request, where: r.id == ^request_id)
          |> Repo.update_all(
            set: [status: "completada", lab_order_id: order.id, updated_at: now()]
          )

          broadcast(request_id)
          {:ok, order}

        {:error, reason} ->
          # Give the request back so the lab owner can retry.
          from(r in Request, where: r.id == ^request_id)
          |> Repo.update_all(set: [status: "aceptada", updated_at: now()])

          {:error, reason}
      end
    else
      {:error, _} = error -> error
      _ -> {:error, :not_scheduled}
    end
  end

  # An exception while building the bag must not leave the request stuck in "recogiendo"
  # (no screen offers a way out of that state and it would eat one of the customer's open slots).
  defp safe_create_order(user, attrs, rolls) do
    Lab.create_order(user, attrs, rolls)
  rescue
    exception ->
      require Logger
      Logger.error("Lab pickup could not create the bag: " <> Exception.message(exception))
      {:error, :exception}
  end

  # ---------------------------------------------------------------------------

  defp decide(request_id, from_status, to_status, user, fields) do
    from(r in Request, where: r.id == ^request_id and r.status == ^from_status)
    |> Repo.update_all(
      set:
        [status: to_status, decided_by_id: user.id, decided_at: now(), updated_at: now()] ++
          fields
    )
  end

  defp authorize(user), do: if(Lab.lab_manager?(user), do: :ok, else: {:error, :forbidden})

  defp parse_date(%Date{} = d), do: check_future(d)

  defp parse_date(value) when is_binary(value) do
    case Date.from_iso8601(value) do
      {:ok, d} -> check_future(d)
      _ -> {:error, :invalid_date}
    end
  end

  defp parse_date(_), do: {:error, :invalid_date}

  # Mexico City is a fixed UTC-6 (no DST).
  defp check_future(date) do
    today = DateTime.utc_now() |> DateTime.add(-6 * 3600) |> DateTime.to_date()
    if Date.compare(date, today) == :lt, do: {:error, :date_in_past}, else: {:ok, date}
  end

  defp broadcast(id), do: Phoenix.PubSub.broadcast(CRC.PubSub, @topic, {:lab_request_updated, id})
  defp now, do: DateTime.utc_now() |> DateTime.truncate(:second)

  defp to_int(v) when is_integer(v), do: v

  defp to_int(v) when is_binary(v) do
    case Integer.parse(v) do
      {i, ""} -> i
      _ -> nil
    end
  end

  defp to_int(_), do: nil

  defp blank_to_nil(nil, _), do: nil

  defp blank_to_nil(v, max) when is_binary(v) do
    case String.trim(v) do
      "" -> nil
      t -> String.slice(t, 0, max)
    end
  end
end
