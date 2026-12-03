defmodule CRC.Lab.OrderEmail do
  @moduledoc """
  Customer-facing status emails of La Vera Film House (inline styles: email clients ignore CSS files).
  Tone: close, «tú», no jargon.
  """
  import Swoosh.Email

  @doc "Statuses that trigger an email. `listo` and `entregado` stay quiet in this phase."
  def notified_statuses, do: ~w(recibido recogido en_proceso devuelto)

  @spec status_update(struct(), String.t()) :: Swoosh.Email.t()
  def status_update(order, tracking_url), do: build(order, copy_for(order), tracking_url)

  @doc "«Tus fotos están listas»: sent when the lab owner publishes the gallery."
  def photos_ready(order, url, %DateTime{} = expires_at) do
    copy = %{
      subject: "Tus fotos están listas",
      headline: "Tus fotos ya están listas",
      body:
        "Ya puedes ver y descargar las fotos de la bolsa #{order.code}. " <>
          "Estarán disponibles hasta el #{long_date(expires_at)}; pasado ese día las borramos, así que descárgalas antes.",
      cta: "Ver mis fotos"
    }

    build(order, copy, url)
  end

  @doc "Reminder sent three days before the gallery is deleted."
  def photos_reminder(order, url, %DateTime{} = expires_at) do
    copy = %{
      subject: "Tus fotos se borran pronto",
      headline: "Descarga tus fotos antes del #{long_date(expires_at)}",
      body:
        "Tus fotos de la bolsa #{order.code} estarán disponibles solo hasta el #{long_date(expires_at)}. " <>
          "Después las borramos y ya no podremos recuperarlas.",
      cta: "Descargar mis fotos"
    }

    build(order, copy, url)
  end

  defp build(order, copy, url) do
    new()
    |> to({order.customer.name, order.customer.email})
    |> from(from_address())
    |> subject("#{copy.subject} · bolsa #{order.code}")
    |> html_body(html(order, copy, url))
    |> text_body(text(order, copy, url))
  end

  @months ~w(enero febrero marzo abril mayo junio julio agosto septiembre octubre noviembre diciembre)

  # Mexico City is a fixed UTC-6 (no DST since 2022).
  defp long_date(%DateTime{} = dt) do
    l = DateTime.add(dt, -6 * 3600, :second)
    "#{l.day} de #{Enum.at(@months, l.month - 1)}"
  end

  defp from_address do
    {"La Vera Film House · CRC",
     Application.get_env(:crc, :mailer_from_address, "noreply@caferaicescultura.cafe")}
  end

  defp copy_for(%{status: "recibido"} = o) do
    %{
      subject: "Recibimos tus rollos",
      headline: "Dejaste tus rollos en CRC",
      body:
        "Guardamos #{rolls(o)} en la bolsa #{o.code}. Miguel, de La Vera Film House, pasa por ellos y te avisamos en cada paso."
    }
  end

  defp copy_for(%{status: "recogido"} = o) do
    %{
      subject: "Miguel ya recogió tus rollos",
      headline: "Tus rollos van camino al laboratorio",
      body: "Ya recogieron #{rolls(o)} de la bolsa #{o.code}. En breve empieza el revelado."
    }
  end

  defp copy_for(%{status: "en_proceso"} = o) do
    %{
      subject: "Estamos revelando tus rollos",
      headline: "Tus rollos están en revelado",
      body: "La bolsa #{o.code} ya está en proceso. Cuando regrese al café te avisamos."
    }
  end

  defp copy_for(%{status: "devuelto"} = o) do
    %{
      subject: "Tus rollos te esperan en CRC",
      headline: "Ya puedes pasar por tus rollos",
      body:
        "La bolsa #{o.code} ya está en el café. Pasa por ella cuando quieras; el pago se hace ahí: #{money(o.total)}."
    }
  end

  defp rolls(%{rolls: [_]}), do: "tu rollo"
  defp rolls(%{rolls: r}), do: "tus #{length(r)} rollos"

  defp money(total) do
    d = Decimal.round(total, 2)

    if Decimal.equal?(d, Decimal.round(d, 0)),
      do: "$" <> Decimal.to_string(Decimal.round(d, 0), :normal),
      else: "$" <> Decimal.to_string(d, :normal)
  end

  defp first_name(name), do: name |> String.split() |> List.first()

  defp esc(text), do: text |> Phoenix.HTML.html_escape() |> Phoenix.HTML.safe_to_string()

  defp text(order, copy, url) do
    """
    Hola, #{first_name(order.customer.name)}:

    #{copy.headline}

    #{copy.body}

    #{Map.get(copy, :cta, "Mira el avance")}: #{url}

    La Vera Film House · Café Raíces y Cultura
    """
  end

  defp html(order, copy, url) do
    """
    <!DOCTYPE html>
    <html lang="es">
    <head>
      <meta charset="UTF-8" />
      <meta name="viewport" content="width=device-width, initial-scale=1.0" />
      <title>#{esc(copy.subject)}</title>
    </head>
    <body style="margin:0;padding:0;background-color:#f5f0e8;font-family:'Helvetica Neue',Helvetica,Arial,sans-serif;">
      <table role="presentation" cellpadding="0" cellspacing="0" width="100%" style="background-color:#f5f0e8;padding:32px 16px;">
        <tr><td align="center">
          <table role="presentation" cellpadding="0" cellspacing="0" width="100%" style="max-width:520px;">
            <tr><td align="center" style="padding-bottom:20px;">
              <p style="margin:0;font-size:15px;font-weight:700;color:#5c3d1e;">La Vera Film House</p>
              <p style="margin:2px 0 0;font-size:12px;color:#9c7a5a;">en Café Raíces y Cultura</p>
            </td></tr>
            <tr><td style="background-color:#ffffff;border-radius:16px;padding:32px 28px;">
              <p style="margin:0 0 6px;font-size:14px;color:#6b6b6b;">Hola, #{esc(first_name(order.customer.name))}</p>
              <h1 style="margin:0 0 14px;font-size:22px;line-height:1.25;color:#1a1a1a;">#{esc(copy.headline)}</h1>
              <p style="margin:0 0 20px;font-size:15px;line-height:1.6;color:#333333;">#{esc(copy.body)}</p>
              <p style="margin:0 0 24px;font-size:14px;color:#6b6b6b;">Bolsa <strong style="font-family:Menlo,Consolas,monospace;letter-spacing:1px;color:#1a1a1a;">#{esc(order.code)}</strong></p>
              <a href="#{esc(url)}" style="display:inline-block;background-color:#5c3d1e;color:#ffffff;text-decoration:none;font-size:15px;font-weight:600;padding:13px 24px;border-radius:10px;">#{esc(Map.get(copy, :cta, "Ver el avance"))}</a>
            </td></tr>
            <tr><td align="center" style="padding-top:18px;font-size:12px;color:#9c7a5a;">
              Guarda este correo: el botón siempre muestra en qué va tu bolsa.
            </td></tr>
          </table>
        </td></tr>
      </table>
    </body>
    </html>
    """
  end
end
