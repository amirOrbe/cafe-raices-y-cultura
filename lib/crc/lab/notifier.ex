defmodule CRC.Lab.Notifier do
  @moduledoc """
  Sends the customer a status email when an order reaches a milestone and records
  it on the event (`emailed_at`) so staff can see the customer was told.

  Delivery runs in a supervised task and never blocks or fails the caller; errors
  are only logged. Mode comes from `config :crc, :lab_notifications` —
  `:async` (default), `:sync` or `:off` (tests). A process can override it with
  `Process.put(:lab_notifications, mode)`.
  """
  require Logger

  alias CRC.{Mailer, Repo}
  alias CRC.Lab.{Order, OrderEmail, OrderEvent}

  @doc "Fire-and-forget entry point used by `CRC.Lab` after a status change."
  def notify(order_id, event_id) do
    case mode() do
      :off -> :ok
      :sync -> deliver(order_id, event_id)
      :async -> start_task(order_id, event_id)
    end
  end

  defp start_task(order_id, event_id) do
    Task.Supervisor.start_child(CRC.TaskSupervisor, fn -> deliver(order_id, event_id) end)
    :ok
  end

  @doc """
  Pickup-request emails: `:new` goes to every active lab manager, `:accepted` / `:rejected` to the
  customer. Same modes as `notify/2`; failures are only logged.
  """
  def notify_request(request_id, kind) when kind in [:new, :accepted, :rejected] do
    case mode() do
      :off ->
        :ok

      :sync ->
        deliver_request(request_id, kind)

      :async ->
        Task.Supervisor.start_child(CRC.TaskSupervisor, fn ->
          deliver_request(request_id, kind)
        end)

        :ok
    end
  end

  def deliver_request(request_id, kind) do
    request = CRC.Lab.Requests.get!(request_id)
    base = CRCWeb.Endpoint.url()

    emails =
      case kind do
        :new ->
          for manager <- lab_managers() do
            CRC.CustomerEmail.request_for_lab(
              manager,
              request,
              request.customer,
              base <> "/laboratorio/solicitudes"
            )
          end

        :accepted ->
          customer_emails(request, &CRC.CustomerEmail.request_accepted/3, base <> "/mi-cuenta")

        :rejected ->
          customer_emails(request, &CRC.CustomerEmail.request_rejected/3, base <> "/mi-cuenta")
      end

    Enum.each(emails, fn email ->
      case Mailer.deliver(email) do
        {:ok, _} -> :ok
        {:error, reason} -> Logger.error("Lab request email (#{kind}) failed: #{inspect(reason)}")
      end
    end)

    :ok
  rescue
    e -> Logger.error("Lab request email (#{kind}) crashed: #{Exception.message(e)}")
  end

  defp customer_emails(request, builder, url) do
    if blank?(request.customer.email), do: [], else: [builder.(request.customer, request, url)]
  end

  defp lab_managers do
    import Ecto.Query
    CRC.Repo.all(from u in CRC.Accounts.User, where: u.is_active == true and u.role == "lab")
  end

  @doc "Photo-gallery emails (`:ready` on publish, `:reminder` before deletion); same modes as `notify/2`."
  def notify_gallery(order_id, kind) when kind in [:ready, :reminder] do
    case mode() do
      :off ->
        :ok

      :sync ->
        deliver_gallery(order_id, kind)

      :async ->
        Task.Supervisor.start_child(CRC.TaskSupervisor, fn -> deliver_gallery(order_id, kind) end)
        :ok
    end
  end

  @doc "Delivers a gallery email now. Returns `:ok`, `{:skipped, reason}` or `{:error, reason}`."
  def deliver_gallery(order_id, kind) do
    with %Order{} = order <- load(order_id),
         %{expires_at: %DateTime{} = expires_at} <- CRC.Lab.Galleries.get_by_order(order_id) do
      if blank?(order.customer.email) do
        {:skipped, :no_email}
      else
        url = "#{CRCWeb.Endpoint.url()}/rollo/#{order.tracking_token}"

        email =
          case kind do
            :ready -> OrderEmail.photos_ready(order, url, expires_at)
            :reminder -> OrderEmail.photos_reminder(order, url, expires_at)
          end

        case Mailer.deliver(email) do
          {:ok, _} ->
            :ok

          {:error, reason} ->
            Logger.error(
              "Lab gallery email (#{kind}) failed for #{order.code}: #{inspect(reason)}"
            )

            {:error, reason}
        end
      end
    else
      _ -> {:skipped, :not_found}
    end
  end

  defp mode do
    Process.get(:lab_notifications) || Application.get_env(:crc, :lab_notifications, :async)
  end

  @doc """
  Delivers the email for one event now. Returns `:ok`, `{:skipped, reason}` or `{:error, reason}`.
  """
  def deliver(order_id, event_id) do
    with %OrderEvent{} = event <- Repo.get(OrderEvent, event_id),
         %Order{} = order <- load(order_id) do
      cond do
        event.to_status not in OrderEmail.notified_statuses() -> {:skipped, :quiet_status}
        blank?(order.customer.email) -> {:skipped, :no_email}
        not is_nil(event.emailed_at) -> {:skipped, :already_sent}
        true -> send_email(order, event)
      end
    else
      _ -> {:skipped, :not_found}
    end
  end

  defp load(id), do: Order |> Repo.get(id) |> Repo.preload([:customer, :rolls])

  defp send_email(order, event) do
    # The email speaks about the status the event moved to, not whatever it is now.
    order = %{order | status: event.to_status}
    url = "#{CRCWeb.Endpoint.url()}/rollo/#{order.tracking_token}"

    case order |> OrderEmail.status_update(url) |> Mailer.deliver() do
      {:ok, _} ->
        now = DateTime.utc_now() |> DateTime.truncate(:second)
        event |> Ecto.Changeset.change(emailed_at: now) |> Repo.update!()
        Phoenix.PubSub.broadcast(CRC.PubSub, "lab", {:lab_order_updated, order.id})
        :ok

      {:error, reason} ->
        Logger.error(
          "Lab status email failed for #{order.code} (#{event.to_status}): #{inspect(reason)}"
        )

        {:error, reason}
    end
  end

  defp blank?(v), do: is_nil(v) or String.trim(v) == ""
end
