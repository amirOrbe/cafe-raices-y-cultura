import Config

# Configure your database
#
# The MIX_TEST_PARTITION environment variable can be used
# to provide built-in test partitioning in CI environment.
# Run `mix help test` for more information.
config :crc, CRC.Repo,
  username: "postgres",
  password: "postgres",
  hostname: "localhost",
  database: "crc_test#{System.get_env("MIX_TEST_PARTITION")}",
  pool: Ecto.Adapters.SQL.Sandbox,
  pool_size: System.schedulers_online() * 2,
  # Each test shares one connection, including Ecto's parallel preloads, so
  # queries queue up under load. The default 100 ms makes them fail at random.
  queue_target: 5_000

# We don't run a server during test. If one is required,
# you can enable the server option below.
config :crc, CRCWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: 4002],
  secret_key_base: "Tl0nj9A17RalNf01Kks+8412MhQAsOimKkJvZeRMvFFBKNu4x4UeSocaULA7VnhS",
  server: false

# In test we don't send emails
config :crc, CRC.Mailer, adapter: Swoosh.Adapters.Test

# Lab status emails: off by default in tests; Notifier tests opt in per process.
config :crc, :lab_notifications, :off

config :crc, :start_gallery_janitor, false

# La Vera photo storage in tests: files under the system tmp dir.
config :crc, :lab_storage,
  adapter: CRC.Lab.Storage.Local,
  root: Path.join(System.tmp_dir!(), "crc_lab_storage_test")

# Disable swoosh api client as it is only required for production adapters
config :swoosh, :api_client, false

# Print only warnings and errors during test
config :logger, level: :warning

# Initialize plugs at runtime for faster test compilation
config :phoenix, :plug_init_mode, :runtime

# Enable helpful, but potentially expensive runtime checks
config :phoenix_live_view,
  enable_expensive_runtime_checks: true
