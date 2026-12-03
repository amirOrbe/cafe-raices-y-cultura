defmodule CRC.CustomerEmail do
  @moduledoc """
  Emails addressed to customers (and the heads-up to the lab owner about a new request).
  One shared layout; every interpolated value is HTML-escaped. Tone: close, informal «tú».
  """
  import Swoosh.Email

  @months ~w(enero febrero marzo abril mayo junio julio agosto septiembre octubre noviembre diciembre)

  def confirm_account(%{name: name, email: email}, url) do
    build(
      {name, email},
      "Confirma tu correo · Café Raíces y Cultura",
      "Confirma tu correo, #{first_name(name)}",
      [
        "Gracias por crear tu cuenta. Confirma tu correo para poder pedir que La Vera Film House recoja tus rollos.",
        "El enlace es válido por 7 días."
      ],
      "Confirmar mi correo",
      url
    )
  end

  def already_registered(%{name: name, email: email}, url) do
    build(
      {name, email},
      "Ya tienes una cuenta · Café Raíces y Cultura",
      "Ya tienes una cuenta",
      [
        "Alguien intentó crear una cuenta con este correo, pero ya tienes una. Si fuiste tú, solo inicia sesión; si no recuerdas tu contraseña, puedes recuperarla desde esa pantalla.",
        "Si no fuiste tú, puedes ignorar este mensaje."
      ],
      "Iniciar sesión",
      url
    )
  end

  @doc "Heads-up to a lab manager: a customer asked for a pickup."
  def request_for_lab(%{name: name, email: email}, request, customer, url) do
    build(
      {name, email},
      "Nueva solicitud de recolección · #{customer.name}",
      "Nueva solicitud de recolección",
      [
        "#{customer.name} pidió que pases por #{rolls_text(request)}.",
        "Dirección: #{request.pickup_address}"
      ],
      "Revisar solicitud",
      url
    )
  end

  def request_accepted(customer, request, url) do
    when_text =
      case request.scheduled_on do
        %Date{} = d -> "Pasaremos el #{long_date(d)}."
        _ -> "Te avisaremos cuándo pasamos."
      end

    note =
      if blank?(request.response_note), do: [], else: ["Nota de Miguel: #{request.response_note}"]

    build(
      {customer.name, customer.email},
      "Aceptamos tu solicitud · La Vera Film House",
      "Aceptamos tu solicitud",
      [when_text, "Dirección: #{request.pickup_address}"] ++ note,
      "Ver mi cuenta",
      url
    )
  end

  def request_rejected(customer, request, url) do
    reason =
      if blank?(request.response_note),
        do: [],
        else: ["Motivo: #{request.response_note}"]

    build(
      {customer.name, customer.email},
      "Sobre tu solicitud · La Vera Film House",
      "Por ahora no podemos recoger tus rollos",
      ["Lo sentimos, no podremos atender esta solicitud."] ++
        reason ++ ["Puedes dejar tus rollos directamente en el café."],
      "Ver mi cuenta",
      url
    )
  end

  # ---------------------------------------------------------------------------

  defp build(to, subject, headline, paragraphs, cta, url) do
    new()
    |> to(to)
    |> from(
      {"Café Raíces y Cultura",
       Application.get_env(:crc, :mailer_from_address, "noreply@caferaicescultura.cafe")}
    )
    |> subject(subject)
    |> html_body(html(headline, paragraphs, cta, url))
    |> text_body(text(headline, paragraphs, cta, url))
  end

  defp html(headline, paragraphs, cta, url) do
    body =
      Enum.map_join(paragraphs, "", fn p ->
        ~s(<p style="margin:0 0 14px;font-size:15px;line-height:1.6;color:#444;">#{esc(p)}</p>)
      end)

    """
    <!DOCTYPE html>
    <html lang="es"><head><meta charset="UTF-8" /><meta name="viewport" content="width=device-width, initial-scale=1.0" /></head>
    <body style="margin:0;padding:0;background-color:#f5f0e8;font-family:'Helvetica Neue',Helvetica,Arial,sans-serif;">
      <table role="presentation" width="100%" style="background-color:#f5f0e8;padding:32px 16px;"><tr><td align="center">
        <table role="presentation" width="100%" style="max-width:560px;">
          <tr><td align="center" style="padding-bottom:20px;font-size:14px;font-weight:700;color:#5c3d1e;">Café Raíces y Cultura · La Vera Film House</td></tr>
          <tr><td style="background:#ffffff;border-radius:16px;padding:32px 28px;">
            <h1 style="margin:0 0 16px;font-size:21px;color:#1a1a1a;">#{esc(headline)}</h1>
            #{body}
            <a href="#{esc(url)}" style="display:inline-block;margin-top:10px;background:#6b4226;color:#ffffff;text-decoration:none;font-weight:600;padding:13px 24px;border-radius:10px;">#{esc(cta)}</a>
          </td></tr>
        </table>
      </td></tr></table>
    </body></html>
    """
  end

  defp text(headline, paragraphs, cta, url) do
    Enum.join(
      [headline, "" | paragraphs] ++ ["", "#{cta}: #{url}", "", "— Café Raíces y Cultura"],
      "\n"
    )
  end

  defp rolls_text(%{rolls: rolls}) do
    case length(rolls) do
      1 -> "1 rollo"
      n -> "#{n} rollos"
    end
  end

  defp long_date(%Date{day: d, month: m}), do: "#{d} de #{Enum.at(@months, m - 1)}"

  defp first_name(name), do: name |> String.split() |> List.first()
  defp blank?(v), do: is_nil(v) or String.trim(v) == ""
  defp esc(v), do: v |> to_string() |> Phoenix.HTML.html_escape() |> Phoenix.HTML.safe_to_string()
end
