defmodule CRC.Application do
  # See https://hexdocs.pm/elixir/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    # Run pending Ecto migrations automatically on startup in production.
    # DATABASE_URL is only set in production (Fly secret) — safe in dev/test.
    # Ecto.Migrator.with_repo starts a temporary repo pool, so this runs
    # before the main supervision tree and doesn't conflict with CRC.Repo.
    if System.get_env("DATABASE_URL") do
      CRC.Release.migrate()
    end

    children = [
      CRCWeb.Telemetry,
      CRC.Repo,
      {DNSCluster, query: Application.get_env(:crc, :dns_cluster_query) || :ignore},
      {Phoenix.PubSub, name: CRC.PubSub},
      CRC.RateLimiter,
      # Fire-and-forget work (emails) that must be logged if it crashes and
      # get a chance to finish when the machine shuts down.
      {Task.Supervisor, name: CRC.TaskSupervisor}
    ]

    # Photo-gallery reminders and cleanup; off in tests (they call run_maintenance/1 directly).
    children = children ++ gallery_janitor() ++ [CRCWeb.Endpoint]

    # See https://hexdocs.pm/elixir/Supervisor.html
    # for other strategies and supported options
    opts = [strategy: :one_for_one, name: CRC.Supervisor]
    Supervisor.start_link(children, opts)
  end

  defp gallery_janitor do
    if Application.get_env(:crc, :start_gallery_janitor, true),
      do: [CRC.Lab.GalleryJanitor],
      else: []
  end

  # Tell Phoenix to update the endpoint configuration
  # whenever the application is updated.
  @impl true
  def config_change(changed, _new, removed) do
    CRCWeb.Endpoint.config_change(changed, removed)
    :ok
  end
end
