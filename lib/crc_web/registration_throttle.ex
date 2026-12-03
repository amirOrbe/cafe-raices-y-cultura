defmodule CRCWeb.RegistrationThrottle do
  @moduledoc """
  Limits sign-ups per IP so the public form cannot be used to flood us (or a victim's inbox)
  with confirmation emails. Every attempt counts, successful or not.
  """
  alias CRC.RateLimiter

  @window :timer.hours(1)
  @max_per_ip 40

  def message, do: "Demasiados intentos desde esta conexión. Intenta de nuevo en un rato."

  @spec reserve(Plug.Conn.t()) :: :ok | :error
  def reserve(conn), do: RateLimiter.hit({:register_ip, client_ip(conn)}, @max_per_ip, @window)

  # Fly's proxy sets fly-client-ip; the socket peer would be the proxy itself.
  defp client_ip(conn) do
    case Plug.Conn.get_req_header(conn, "fly-client-ip") do
      [ip | _] -> ip
      [] -> conn.remote_ip |> :inet.ntoa() |> to_string()
    end
  end
end
