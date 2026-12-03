defmodule CRC.WhatsApp do
  @moduledoc """
  Minimal client for the WhatsApp Cloud API (Meta Graph API).

  Config (`config :crc, :whatsapp`), read at call time so it can be set from
  env vars in `config/runtime.exs`:

    * `:access_token`    — Bearer token (temporary from the dev console, or a
                           permanent System User token in production)
    * `:phone_number_id` — the sender's Phone Number ID
    * `:api_version`     — Graph API version (default `"v25.0"`)
    * `:req_options`     — extra options merged into the Req request (tests)

  Business-initiated messages must use an approved template. Free-form text
  only works inside the 24h window after the customer last wrote to us.
  """

  @base_url "https://graph.facebook.com"
  @default_api_version "v25.0"

  @doc """
  Sends an approved template to `to` (digits only, with country code,
  e.g. `"525512345678"`).

  `body_params` fills the template's `{{1}}`, `{{2}}`… body variables.
  """
  def send_template(to, template_name, opts \\ []) do
    language = Keyword.get(opts, :language, "es_MX")
    body_params = Keyword.get(opts, :body_params, [])

    template =
      %{name: template_name, language: %{code: language}}
      |> maybe_put_components(body_params)

    post_message(%{
      messaging_product: "whatsapp",
      to: normalize_phone(to),
      type: "template",
      template: template
    })
  end

  @doc "Sends a free-form text message (only valid inside the 24h window)."
  def send_text(to, text) do
    post_message(%{
      messaging_product: "whatsapp",
      to: normalize_phone(to),
      type: "text",
      text: %{body: text}
    })
  end

  @doc "Strips everything but digits from a phone number."
  def normalize_phone(phone), do: String.replace(phone, ~r/\D/, "")

  defp maybe_put_components(template, []), do: template

  defp maybe_put_components(template, params) do
    parameters = Enum.map(params, &%{type: "text", text: to_string(&1)})
    Map.put(template, :components, [%{type: "body", parameters: parameters}])
  end

  defp post_message(payload) do
    config = Application.get_env(:crc, :whatsapp, [])

    with {:ok, token} <- fetch_config(config, :access_token),
         {:ok, phone_number_id} <- fetch_config(config, :phone_number_id) do
      version = Keyword.get(config, :api_version, @default_api_version)

      [
        url: "#{@base_url}/#{version}/#{phone_number_id}/messages",
        json: payload,
        auth: {:bearer, token},
        receive_timeout: 10_000,
        retry: false
      ]
      |> Keyword.merge(Keyword.get(config, :req_options, []))
      |> Req.post()
      |> handle_response()
    end
  end

  defp fetch_config(config, key) do
    case Keyword.get(config, key) do
      value when is_binary(value) and value != "" -> {:ok, value}
      _ -> {:error, {:missing_config, key}}
    end
  end

  defp handle_response({:ok, %{status: status, body: %{"messages" => [%{"id" => id} | _]}}})
       when status in 200..299,
       do: {:ok, id}

  defp handle_response({:ok, %{status: status, body: body}}), do: {:error, {status, body}}
  defp handle_response({:error, reason}), do: {:error, reason}
end
