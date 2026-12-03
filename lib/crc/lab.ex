defmodule CRC.Lab do
  @moduledoc """
  La Vera Film House — film development lab operated by a CRC collaborator.

  Customers leave rolls at the café (or the lab owner collects them at the
  customer's home); each bag gets a short unique code. The order moves through a
  fixed set of statuses and every change is logged as an event (chain of custody).

  Money here is deliberately separate from café `Orders`: the customer pays CRC,
  but the revenue belongs to the lab and is settled later, so it must not mix
  into café finances.
  """

  import Ecto.Query, warn: false

  alias CRC.Accounts.User
  alias CRC.Lab.{Notifier, Order, OrderEvent, Roll, Service}
  alias CRC.Repo

  @topic "lab"

  # Alphabet without look-alikes (0/O, 1/I/L) so a code read off a paper bag is unambiguous.
  @code_alphabet ~c"23456789ABCDEFGHJKMNPQRSTUVWXYZ"
  @code_length 4
  @max_code_attempts 8

  # status => statuses it may move to
  @graph %{
    "recibido" => ~w(recogido cancelado),
    "recogido" => ~w(en_proceso cancelado),
    "en_proceso" => ~w(listo devuelto),
    "listo" => ~w(devuelto),
    "devuelto" => ~w(entregado),
    "entregado" => [],
    "cancelado" => []
  }

  # role => statuses that role may move an order *into*
  @role_targets %{
    "lab" => ~w(recogido en_proceso listo devuelto cancelado),
    "empleado" => ~w(entregado cancelado),
    "admin" => ~w(recogido en_proceso listo devuelto entregado cancelado)
  }

  @active_statuses ~w(recibido recogido en_proceso listo devuelto)

  def subscribe, do: Phoenix.PubSub.subscribe(CRC.PubSub, @topic)

  # Emails the customer about the event just recorded (last one on the order).
  defp notify_customer(result) do
    with {:ok, %{events: events} = order} <- result, [_ | _] <- events do
      Notifier.notify(order.id, List.last(events).id)
    end

    result
  end

  defp broadcast(result) do
    with {:ok, order} <- result do
      Phoenix.PubSub.broadcast(CRC.PubSub, @topic, {:lab_order_updated, order.id})
    end

    result
  end

  # ---------------------------------------------------------------------------
  # Access
  # ---------------------------------------------------------------------------

  @doc "Whether a user may enter the lab section at all (active lab owner, staff or admin)."
  def can_access?(%User{is_active: true, role: role}) when role in ~w(lab empleado admin),
    do: true

  def can_access?(_), do: false

  @doc "Whether the user manages the lab itself (catalog, collecting, processing)."
  def lab_manager?(%User{is_active: true, role: role}) when role in ~w(lab admin), do: true
  def lab_manager?(_), do: false

  # ---------------------------------------------------------------------------
  # Catalog
  # ---------------------------------------------------------------------------

  def list_services(opts \\ []) do
    Service
    |> then(fn q -> if opts[:only_active], do: where(q, [s], s.active == true), else: q end)
    |> order_by([s], asc: s.kind, asc: s.position, asc: s.id)
    |> Repo.all()
  end

  def get_service!(id), do: Repo.get!(Service, id)

  @doc "Active catalog indexed by id — what `price_roll/2` and the reception form price against."
  def services_by_id, do: list_services(only_active: true) |> Map.new(&{&1.id, &1})

  @doc """
  Prices one roll (same params as `create_order/3`) without saving anything.
  Returns `{:ok, line_total}` or `{:error, message}`; used for the live total in the form.
  """
  def price_roll(params, services) do
    with {:ok, roll} <- build_roll(params, services), do: {:ok, roll.line_total}
  end

  def change_service(%Service{} = service, attrs \\ %{}), do: Service.changeset(service, attrs)

  def create_service(attrs), do: %Service{} |> Service.changeset(attrs) |> Repo.insert()

  def update_service(%Service{} = service, attrs),
    do: service |> Service.changeset(attrs) |> Repo.update()

  # ---------------------------------------------------------------------------
  # Orders — queries
  # ---------------------------------------------------------------------------

  @doc """
  Lists orders, newest first. Options: `:statuses` (list), `:query` (code,
  customer name or phone), `:customer_id`, `:limit`.
  """
  def list_orders(opts \\ []) do
    Order
    |> maybe_filter_statuses(opts[:statuses])
    |> maybe_filter_customer(opts[:customer_id])
    |> maybe_search(opts[:query])
    |> order_by([o], desc: o.inserted_at, desc: o.id)
    |> limit(^Keyword.get(opts, :limit, 200))
    |> preload([:customer, :rolls])
    |> Repo.all()
  end

  defp maybe_filter_statuses(q, nil), do: q
  defp maybe_filter_statuses(q, statuses), do: where(q, [o], o.status in ^statuses)

  defp maybe_filter_customer(q, nil), do: q
  defp maybe_filter_customer(q, id), do: where(q, [o], o.customer_id == ^id)

  defp maybe_search(q, nil), do: q

  defp maybe_search(q, text) do
    case String.trim(text) do
      "" ->
        q

      t ->
        like = "%" <> String.replace(t, ~r/[%_\\]/, "\\\\\\0") <> "%"

        q
        |> join(:inner, [o], c in assoc(o, :customer))
        |> where(
          [o, c],
          ilike(o.code, ^like) or ilike(c.name, ^like) or ilike(c.phone, ^like)
        )
    end
  end

  def active_statuses, do: @active_statuses

  def get_order!(id) do
    Order
    |> Repo.get!(id)
    |> Repo.preload([
      :customer,
      :created_by,
      :rolls,
      events: {from(e in OrderEvent, order_by: [asc: e.id]), [:user]}
    ])
  end

  def get_order_by_code(code) when is_binary(code) do
    code = code |> String.trim() |> String.upcase()
    code = if String.starts_with?(code, "LV-"), do: code, else: "LV-" <> code
    Repo.get_by(Order, code: code)
  end

  @doc "Public lookup by the long random token; raises when it does not exist."
  def get_order_by_token!(token) when is_binary(token) do
    Order
    |> Repo.get_by!(tracking_token: token)
    |> Repo.preload([:customer, :rolls, events: from(e in OrderEvent, order_by: [asc: e.id])])
  end

  def status_counts do
    Order
    |> group_by([o], o.status)
    |> select([o], {o.status, count(o.id)})
    |> Repo.all()
    |> Map.new()
  end

  # ---------------------------------------------------------------------------
  # Orders — creation
  # ---------------------------------------------------------------------------

  @doc """
  Creates an order with its rolls in one transaction and logs the first event.

  `roll_params` is a list of maps with `"format"`, `"film_label"`,
  `"service_id"`, `"custom_price"` (only for quote-only services) and
  `"extra_ids"`. Prices are snapshotted from the catalog.

  Counter orders start as `recibido`; home pickups (created by the lab owner in
  the field) start as `recogido`.
  """
  def create_order(%User{} = user, attrs, roll_params) when is_list(roll_params) do
    attrs = Map.new(attrs, fn {k, v} -> {to_string(k), v} end)
    changeset = Order.create_changeset(%Order{created_by_id: user.id}, attrs)

    with true <- can_access?(user) || {:error, :forbidden},
         {:ok, rolls} <- build_rolls(roll_params) do
      if changeset.valid? do
        insert_order(user, changeset, rolls)
      else
        {:error, %{changeset | action: :insert}}
      end
    else
      {:error, :forbidden} = err ->
        err

      {:error, message} when is_binary(message) ->
        {:error, Ecto.Changeset.add_error(%{changeset | action: :insert}, :rolls, message)}
    end
  end

  defp insert_order(user, changeset, rolls) do
    status =
      if Ecto.Changeset.get_field(changeset, :origin) == "domicilio",
        do: "recogido",
        else: "recibido"

    total = rolls |> Enum.map(& &1.line_total) |> Enum.reduce(Decimal.new(0), &Decimal.add/2)

    Repo.transaction(fn ->
      order =
        changeset
        |> Ecto.Changeset.put_change(:status, status)
        |> Ecto.Changeset.put_change(:total, total)
        |> Ecto.Changeset.put_change(:tracking_token, generate_token())
        |> insert_with_unique_code(@max_code_attempts)

      Enum.each(rolls, fn roll ->
        %Roll{lab_order_id: order.id} |> Roll.changeset(roll) |> Repo.insert!()
      end)

      log_event!(order.id, nil, status, user.id, nil)
      get_order!(order.id)
    end)
    |> notify_customer()
    |> broadcast()
  end

  defp insert_with_unique_code(_changeset, 0), do: Repo.rollback(:code_exhausted)

  defp insert_with_unique_code(changeset, attempts) do
    changeset =
      changeset
      |> Ecto.Changeset.put_change(:code, generate_code())
      |> Ecto.Changeset.unique_constraint(:code)

    case Repo.insert(changeset) do
      {:ok, order} ->
        order

      {:error, %{errors: errors} = failed} ->
        if Keyword.has_key?(errors, :code),
          do: insert_with_unique_code(changeset, attempts - 1),
          else: Repo.rollback(failed)
    end
  end

  defp build_rolls([]), do: {:error, "agrega al menos un rollo"}

  defp build_rolls(roll_params) do
    services = services_by_id()

    roll_params
    |> Enum.reduce_while({:ok, []}, fn params, {:ok, acc} ->
      case build_roll(params, services) do
        {:ok, roll} -> {:cont, {:ok, [roll | acc]}}
        {:error, _} = err -> {:halt, err}
      end
    end)
    |> case do
      {:ok, rolls} -> {:ok, Enum.reverse(rolls)}
      err -> err
    end
  end

  defp build_roll(params, services) do
    params = Map.new(params, fn {k, v} -> {to_string(k), v} end)
    service = Map.get(services, to_int(params["service_id"]))

    cond do
      is_nil(service) or service.kind != "service" ->
        {:error, "elige el servicio de cada rollo"}

      true ->
        with {:ok, price} <- base_price(service, params["custom_price"]),
             {:ok, extras} <- build_extras(params["extra_ids"], services) do
          extras_total =
            extras
            |> Enum.map(&Decimal.new(&1["price"]))
            |> Enum.reduce(Decimal.new(0), &Decimal.add/2)

          {:ok,
           %{
             format: blank_to(params["format"], "35mm"),
             film_label: blank_to(params["film_label"], nil),
             service_id: service.id,
             service_name: service.name,
             service_price: price,
             extras: extras,
             line_total: Decimal.add(price, extras_total)
           }}
        end
    end
  end

  defp base_price(%Service{needs_quote: true}, custom) do
    case Decimal.parse(to_string(custom || "")) do
      {price, ""} ->
        if Decimal.compare(price, 0) == :lt,
          do: {:error, "el precio cotizado no puede ser negativo"},
          else: {:ok, price}

      _ ->
        {:error, "indica el precio cotizado de la impresión"}
    end
  end

  defp base_price(%Service{price: price}, _), do: {:ok, price}

  defp build_extras(ids, services) do
    ids
    |> List.wrap()
    |> Enum.map(&to_int/1)
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
    |> Enum.map(&Map.get(services, &1))
    |> case do
      list ->
        if Enum.any?(list, &(is_nil(&1) or &1.kind != "extra" or is_nil(&1.price))),
          do: {:error, "un extra ya no está disponible"},
          else:
            {:ok, Enum.map(list, &%{"name" => &1.name, "price" => Decimal.to_string(&1.price)})}
    end
  end

  defp to_int(nil), do: nil
  defp to_int(i) when is_integer(i), do: i

  defp to_int(s) when is_binary(s) do
    case Integer.parse(s) do
      {i, ""} -> i
      _ -> nil
    end
  end

  defp blank_to(v, default) when v in [nil, ""], do: default
  defp blank_to(v, _), do: String.trim(v)

  # ---------------------------------------------------------------------------
  # Orders — transitions
  # ---------------------------------------------------------------------------

  @doc "Statuses this user may move the order into right now."
  def available_transitions(%Order{status: status}, %User{role: role} = user) do
    if can_access?(user) do
      targets = Map.get(@role_targets, role, [])

      @graph
      |> Map.get(status, [])
      |> Enum.filter(&(&1 in targets))
      |> Enum.reject(&(&1 == "cancelado" and role == "empleado" and status != "recibido"))
    else
      []
    end
  end

  @doc """
  Moves an order to `to`, logging the event in the same transaction.
  Delivery (`entregado`) also records the payment: pass `payment: %{"payment_method" => ...}`.
  """
  def transition(%Order{} = order, to, %User{} = user, opts \\ []) do
    note = opts |> Keyword.get(:note) |> blank_to(nil)

    if to in available_transitions(order, user) do
      Repo.transaction(fn ->
        order = Repo.get!(Order, order.id)

        # Re-check against fresh state: someone else may have moved it meanwhile.
        if to not in available_transitions(order, user), do: Repo.rollback(:invalid_transition)

        changeset = Ecto.Changeset.change(order, status: to)

        changeset =
          if to == "entregado" do
            payment = Keyword.get(opts, :payment, %{})

            changeset
            |> Ecto.Changeset.merge(Order.payment_changeset(order, payment))
            |> Ecto.Changeset.put_change(:payment_status, "pagado")
            |> Ecto.Changeset.put_change(
              :paid_at,
              DateTime.utc_now() |> DateTime.truncate(:second)
            )
          else
            changeset
          end

        case Repo.update(changeset) do
          {:ok, updated} ->
            log_event!(updated.id, order.status, to, user.id, note)
            get_order!(updated.id)

          {:error, cs} ->
            Repo.rollback(cs)
        end
      end)
      |> notify_customer()
      |> broadcast()
    else
      {:error, :invalid_transition}
    end
  end

  defp log_event!(order_id, from, to, user_id, note) do
    Repo.insert!(%OrderEvent{
      lab_order_id: order_id,
      from_status: from,
      to_status: to,
      user_id: user_id,
      note: note
    })
  end

  # ---------------------------------------------------------------------------
  # Codes and tokens
  # ---------------------------------------------------------------------------

  @doc false
  def generate_code do
    chars = for _ <- 1..@code_length, into: "", do: <<Enum.random(@code_alphabet)>>
    "LV-" <> chars
  end

  defp generate_token, do: :crypto.strong_rand_bytes(24) |> Base.url_encode64(padding: false)

  # ---------------------------------------------------------------------------
  # Display helpers
  # ---------------------------------------------------------------------------

  def status_label("recibido"), do: "Recibido en CRC"
  def status_label("recogido"), do: "Recogido por La Vera"
  def status_label("en_proceso"), do: "En proceso"
  def status_label("listo"), do: "Fotos listas"
  def status_label("devuelto"), do: "Listo para recoger en CRC"
  def status_label("entregado"), do: "Entregado"
  def status_label("cancelado"), do: "Cancelado"
  def status_label(other), do: other

  def action_label("recogido"), do: "Marcar recogido"
  def action_label("en_proceso"), do: "Iniciar proceso"
  def action_label("listo"), do: "Fotos listas"
  def action_label("devuelto"), do: "Devuelto a CRC"
  def action_label("entregado"), do: "Entregar y cobrar"
  def action_label("cancelado"), do: "Cancelar"
  def action_label(other), do: other
end
