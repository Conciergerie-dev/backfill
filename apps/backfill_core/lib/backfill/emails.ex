# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Emails do
  @moduledoc """
  Swoosh email builders for notification emails.

  Each function returns a `%Swoosh.Email{}` struct ready for delivery. The bell
  notification title/body stay compact at the call site; this module owns the
  fuller email copy, subject, preheader, HTML, and text rendering.
  """

  import Swoosh.Email

  alias Backfill.MailDelivery
  alias Backfill.Money.Currency
  alias Backfill.NotificationPreferences

  @from_name "Backfill"
  @digest_template_types %{
    "digest_daily" => :digest_daily,
    "daily" => :digest_daily,
    :digest_daily => :digest_daily,
    :daily => :digest_daily,
    "digest_weekly" => :digest_weekly,
    "weekly" => :digest_weekly,
    :digest_weekly => :digest_weekly,
    :weekly => :digest_weekly
  }

  def import_failed(to_email, assigns) do
    notification_email(to_email, :import_failed, assigns)
  end

  def connection_degraded(to_email, assigns) do
    notification_email(to_email, :connection_degraded, assigns)
  end

  def connection_unhealthy(to_email, assigns) do
    notification_email(to_email, :connection_unhealthy, assigns)
  end

  def connection_restored(to_email, assigns) do
    notification_email(to_email, :connection_restored, assigns)
  end

  def invite_sent(to_email, assigns) do
    assigns = put_template_type(assigns, :invite_sent)

    new()
    |> to(to_email)
    |> MailDelivery.put_sender(@from_name)
    |> subject("Invitation sent to #{value(assigns, :invited_email)}")
    |> html_body(render_html(:invite_sent, assigns))
    |> text_body(render_text(:invite_sent, assigns))
    |> apply_delivery_metadata(assigns)
  end

  def generic_notification(to_email, assigns) do
    notification_email(to_email, value(assigns, :type, :generic_notification), assigns)
  end

  def digest_notification(to_email, assigns) do
    notification_email(to_email, digest_template_type(assigns), assigns)
  end

  def invoice_payment(to_email, assigns) do
    from_name = value(assigns, :merchant_name, @from_name)

    new()
    |> to(to_email)
    |> MailDelivery.put_sender(from_name)
    |> subject("Invoice #{value(assigns, :invoice_number, "")} from #{from_name}")
    |> html_body(render_html(:invoice_payment, assigns))
    |> text_body(render_text(:invoice_payment, assigns))
  end

  defp notification_email(to_email, type, assigns) do
    type = normalize_type(type)
    assigns = put_template_type(assigns, type)
    template = template(type, assigns)

    new()
    |> to(to_email)
    |> MailDelivery.put_sender(@from_name)
    |> subject(template.subject)
    |> html_body(render_template_html(template, assigns))
    |> text_body(render_template_text(template, assigns))
    |> apply_delivery_metadata(assigns)
  end

  defp template(:import_failed, assigns) do
    connector = value(assigns, :connector, "unknown")
    stream = value(assigns, :stream, "data")
    tenant_name = tenant_name(assigns)
    error_summary = value(assigns, :error_summary, value(assigns, :body, "Unknown error"))
    imported = value(assigns, :items_imported_before_failure)

    saved_text =
      if present?(imported) do
        "Anything imported before the failure was saved (#{imported} items) - nothing was duplicated or lost. Backfill will not retry this import on its own."
      else
        "Anything imported before the failure was saved - nothing was duplicated or lost. Backfill will not retry this import on its own."
      end

    %{
      subject: "Import failed: #{connector}",
      preheader: "Your #{connector} import stopped before finishing - here's what to do.",
      html: [
        h2("Your #{connector} import didn't finish."),
        p("The #{stream} import for #{tenant_name} stopped with an error:"),
        quote_block(error_summary),
        p(saved_text),
        button(
          "Review and retry the import",
          full_url(assigns, value(assigns, :link, "/imports"))
        ),
        p(
          "If the same import keeps failing, the connection itself may need attention - check Settings > Connectors."
        )
      ],
      text: [
        "Your #{connector} import didn't finish.",
        "",
        "The #{stream} import for #{tenant_name} stopped with an error:",
        error_summary,
        "",
        saved_text,
        "",
        "Review and retry the import:",
        full_url(assigns, value(assigns, :link, "/imports")),
        "",
        "If the same import keeps failing, the connection itself may need attention - check Settings > Connectors."
      ]
    }
  end

  defp template(:connection_degraded, assigns) do
    connection_name = value(assigns, :connection_name, "This connection")
    failures = value(assigns, :consecutive_failures, 3)

    %{
      subject: "#{connection_name} is having trouble syncing",
      preheader: "Recent syncs failed. Your data may lag until it recovers.",
      html: [
        h2("#{connection_name} has failed #{failures} syncs in a row."),
        p(
          "Backfill keeps retrying automatically, and your existing data is unaffected - but new transactions from this source are not coming in right now, so your books may be a few hours behind."
        ),
        p(
          "Often this resolves on its own, such as provider hiccups or rate limits. If it does not recover shortly, the connection may need to be reauthorized."
        ),
        button(
          "Check connection status",
          full_url(assigns, value(assigns, :link, "/connectors"))
        ),
        p("We will email you again if this connection goes fully offline - or when it recovers.")
      ],
      text: [
        "#{connection_name} has failed #{failures} syncs in a row.",
        "",
        "Backfill keeps retrying automatically, and your existing data is unaffected - but new transactions from this source are not coming in right now, so your books may be a few hours behind.",
        "",
        "Often this resolves on its own, such as provider hiccups or rate limits. If it does not recover shortly, the connection may need to be reauthorized.",
        "",
        "Check connection status:",
        full_url(assigns, value(assigns, :link, "/connectors")),
        "",
        "We will email you again if this connection goes fully offline - or when it recovers."
      ]
    }
  end

  defp template(:connection_unhealthy, assigns) do
    connection_name = value(assigns, :connection_name, "This connection")
    last_success = format_optional_datetime(value(assigns, :last_success_at))

    last_success_text =
      if present?(last_success), do: "The last successful sync was #{last_success}. ", else: ""

    %{
      subject: "Action needed: #{connection_name} is offline",
      preheader: "Syncing has stopped. Reconnect to keep your books current.",
      html: [
        h2("#{connection_name} has stopped syncing."),
        p(
          "Repeated sync failures mean Backfill can no longer pull data from this source. #{last_success_text}Transactions since then are missing from your books until it is reconnected."
        ),
        p(
          "This usually means the connection needs to be reauthorized - expired credentials or revoked access on the provider side. Reconnecting takes about a minute."
        ),
        button(
          "Reconnect #{connection_name}",
          full_url(assigns, value(assigns, :link, "/connectors"))
        ),
        p("Once it is back, Backfill catches up on everything it missed automatically.")
      ],
      text: [
        "#{connection_name} has stopped syncing.",
        "",
        "Repeated sync failures mean Backfill can no longer pull data from this source. #{last_success_text}Transactions since then are missing from your books until it is reconnected.",
        "",
        "This usually means the connection needs to be reauthorized - expired credentials or revoked access on the provider side. Reconnecting takes about a minute.",
        "",
        "Reconnect #{connection_name}:",
        full_url(assigns, value(assigns, :link, "/connectors")),
        "",
        "Once it is back, Backfill catches up on everything it missed automatically."
      ]
    }
  end

  defp template(:connection_restored, assigns) do
    connection_name = value(assigns, :connection_name, "This connection")

    %{
      subject: "#{connection_name} is syncing again",
      preheader: "All clear - the connection recovered and is catching up.",
      html: [
        h2("Good news - #{connection_name} is back online."),
        p(
          "Syncing has resumed and Backfill is catching up on anything that happened while the connection was down. No action needed; new transactions will appear in your books shortly."
        ),
        button("View your dashboard", full_url(assigns, value(assigns, :link, "/dashboard")))
      ],
      text: [
        "Good news - #{connection_name} is back online.",
        "",
        "Syncing has resumed and Backfill is catching up on anything that happened while the connection was down. No action needed; new transactions will appear in your books shortly.",
        "",
        "View your dashboard:",
        full_url(assigns, value(assigns, :link, "/dashboard"))
      ]
    }
  end

  defp template(:digest_daily, assigns) do
    total = value(assigns, :attention_count, value(assigns, :total, 0))
    tenant_name = tenant_name(assigns)
    period_label = value(assigns, :period_label, value(assigns, :period_start, "today"))

    %{
      subject: "#{total} #{item_label(total)} need your attention - #{tenant_name}",
      preheader: "Items from #{period_label} need a look.",
      html: [
        h2("Good morning - #{total} #{item_label(total)} for #{tenant_name} need a look."),
        paragraphs_html(value(assigns, :body, "")),
        button("Open Backfill", full_url(assigns, value(assigns, :link, "/inbox"))),
        p("You only get this email on days when something needs you. Quiet inbox, quiet email.")
      ],
      text: [
        "Good morning - #{total} #{item_label(total)} for #{tenant_name} need a look.",
        "",
        value(assigns, :body, ""),
        "",
        "Open Backfill:",
        full_url(assigns, value(assigns, :link, "/inbox")),
        "",
        "You only get this email on days when something needs you. Quiet inbox, quiet email."
      ]
    }
  end

  defp template(:digest_weekly, assigns) do
    tenant_name = tenant_name(assigns)

    %{
      subject: "Your week in review - #{tenant_name}",
      preheader: value(assigns, :preheader, "Cash, activity, and open items from last week."),
      html: [
        p("Hi #{first_name(assigns)},"),
        paragraphs_html(value(assigns, :body, "")),
        button("View your dashboard", full_url(assigns, value(assigns, :link, "/dashboard")))
      ],
      text: [
        "Hi #{first_name(assigns)},",
        "",
        value(assigns, :body, ""),
        "",
        "View your dashboard:",
        full_url(assigns, value(assigns, :link, "/dashboard"))
      ]
    }
  end

  defp template(_type, assigns) do
    title = value(assigns, :title, "Backfill notification")
    body = value(assigns, :body, "")

    %{
      subject: title,
      preheader: body,
      html: [
        h2(title),
        p(body),
        button("View in Backfill", full_url(assigns, value(assigns, :link)))
      ],
      text: [title, "", body, "", full_url(assigns, value(assigns, :link))]
    }
  end

  # -- HTML Rendering --

  defp render_template_html(template, assigns) do
    body = template.html |> Enum.reject(&(&1 in ["", nil])) |> Enum.join("\n")
    render_layout(body, template.preheader, assigns)
  end

  defp render_html(type, assigns) do
    render_layout(html_body_for(type, assigns), value(assigns, :preheader, ""), assigns)
  end

  defp render_layout(body, preheader, assigns) do
    """
    <!DOCTYPE html>
    <html>
    <head><meta charset="utf-8"></head>
    <body style="font-family: -apple-system, BlinkMacSystemFont, 'Segoe UI', Roboto, sans-serif; color: #1a1a1a; max-width: 600px; margin: 0 auto; padding: 20px;">
      <span style="display:none;max-height:0;overflow:hidden">#{escape(preheader)}</span>
      <div style="border-bottom: 2px solid #e5e7eb; padding-bottom: 16px; margin-bottom: 24px;">
        <strong style="font-size: 18px;">Backfill</strong>
      </div>
      #{body}
      #{footer_html(assigns)}
    </body>
    </html>
    """
  end

  defp html_body_for(:invite_sent, assigns) do
    """
    #{h2("Invitation Sent")}
    #{p(value(assigns, :title, "An invitation has been sent"))}
    #{p(value(assigns, :body, ""))}
    """
  end

  defp html_body_for(:invoice_payment, assigns) do
    amount_str = format_invoice_amount(value(assigns, :amount), value(assigns, :currency))
    due_str = format_invoice_date(value(assigns, :due_date))
    merchant = escape(value(assigns, :merchant_name, ""))
    invoice_number = escape(value(assigns, :invoice_number, ""))
    payment_url = escape(value(assigns, :payment_url, ""))

    """
    <h2 style="color: #1a1a1a; margin: 0 0 16px 0;">Invoice #{invoice_number}</h2>

    <div style="background: #f9fafb; border: 1px solid #e5e7eb; border-radius: 8px; padding: 16px; margin-bottom: 24px;">
      <table style="width: 100%; font-size: 14px; color: #4b5563;">
        <tr>
          <td style="padding: 4px 0;">From</td>
          <td style="padding: 4px 0; text-align: right; font-weight: 600; color: #1a1a1a;">#{merchant}</td>
        </tr>
        <tr>
          <td style="padding: 4px 0;">Invoice</td>
          <td style="padding: 4px 0; text-align: right; color: #1a1a1a;">#{invoice_number}</td>
        </tr>
        <tr>
          <td style="padding: 4px 0;">Amount Due</td>
          <td style="padding: 4px 0; text-align: right; font-weight: 600; color: #1a1a1a;">#{amount_str}</td>
        </tr>
        #{if due_str != "" do
      "<tr><td style=\"padding: 4px 0;\">Due Date</td><td style=\"padding: 4px 0; text-align: right; color: #1a1a1a;\">#{due_str}</td></tr>"
    else
      ""
    end}
      </table>
    </div>

    <p style="text-align: center;">
      <a href="#{payment_url}" style="display: inline-block; padding: 12px 32px; background: #4f46e5; color: #ffffff; text-decoration: none; border-radius: 8px; font-weight: 600; font-size: 16px;">
        View and Pay Invoice
      </a>
    </p>

    <p style="margin-top: 24px; font-size: 13px; color: #6b7280;">
      If you have questions about this invoice, please contact #{merchant}.
    </p>
    """
  end

  # -- Text Rendering --

  defp render_template_text(template, assigns) do
    body =
      template.text
      |> List.flatten()
      |> Enum.reject(&is_nil/1)
      |> Enum.join("\n")

    [body, footer_text(assigns)]
    |> Enum.reject(&(&1 == ""))
    |> Enum.join("\n")
  end

  defp render_text(type, assigns) do
    [text_body_for(type, assigns), footer_text(assigns)]
    |> Enum.reject(&(&1 == ""))
    |> Enum.join("\n")
  end

  defp text_body_for(:invite_sent, assigns) do
    """
    Invitation Sent

    #{value(assigns, :title, "An invitation has been sent")}

    #{value(assigns, :body, "")}
    """
  end

  defp text_body_for(:invoice_payment, assigns) do
    amount_str = format_invoice_amount(value(assigns, :amount), value(assigns, :currency))
    due_str = format_invoice_date(value(assigns, :due_date))
    merchant = value(assigns, :merchant_name, "")
    invoice_number = value(assigns, :invoice_number, "")
    payment_url = value(assigns, :payment_url, "")

    """
    Invoice #{invoice_number} from #{merchant}

    Amount Due: #{amount_str}
    #{if due_str != "", do: "Due Date: #{due_str}\n", else: ""}
    View and pay your invoice:
    #{payment_url}

    If you have questions about this invoice, please contact #{merchant}.
    """
  end

  # -- Helpers --

  defp put_template_type(assigns, type), do: Map.put(Map.new(assigns), :template_type, type)

  defp digest_template_type(assigns) do
    Map.get(
      @digest_template_types,
      value(assigns, :type, value(assigns, :digest_kind)),
      :digest_notification
    )
  end

  defp normalize_type(type) when is_binary(type) do
    String.to_existing_atom(type)
  rescue
    ArgumentError -> :generic_notification
  end

  defp normalize_type(type) when is_atom(type), do: type
  defp normalize_type(_type), do: :generic_notification

  defp value(assigns, key, default \\ nil) when is_atom(key) do
    metadata = Map.get(assigns, :metadata) || Map.get(assigns, "metadata") || %{}

    Map.get(assigns, key) ||
      Map.get(assigns, Atom.to_string(key)) ||
      Map.get(metadata, key) ||
      Map.get(metadata, Atom.to_string(key)) ||
      default
  end

  defp first_name(assigns) do
    case value(assigns, :first_name) do
      nil -> "there"
      "" -> "there"
      first_name -> first_name
    end
  end

  defp tenant_name(assigns), do: value(assigns, :tenant_name, "your workspace")

  defp full_url(_assigns, nil), do: ""
  defp full_url(_assigns, "http" <> _rest = url), do: url

  defp full_url(assigns, path) do
    app_url = value(assigns, :app_url, NotificationPreferences.base_url())
    path = to_string(path)

    cond do
      String.starts_with?(path, "/") -> "#{app_url}#{path}"
      path == "" -> app_url
      true -> "#{app_url}/#{path}"
    end
  end

  defp h2(text), do: ~s(<h2 style="color: #1a1a1a; margin: 0 0 12px 0;">#{escape(text)}</h2>)

  defp p(text),
    do: ~s(<p style="margin: 0 0 16px 0; color: #4b5563; line-height: 1.5;">#{escape(text)}</p>)

  defp quote_block(text) do
    ~s(<blockquote style="border-left: 3px solid #d1d5db; margin: 0 0 16px 0; padding: 8px 0 8px 12px; color: #374151;">#{escape(text)}</blockquote>)
  end

  defp button(_label, ""), do: ""

  defp button(label, url) do
    """
    <p style="margin: 24px 0;">
      <a href="#{escape(url)}" style="display: inline-block; padding: 10px 18px; background: #2563eb; color: #fff; text-decoration: none; border-radius: 6px; font-weight: 600;">#{escape(label)}</a>
    </p>
    """
  end

  defp item_label(1), do: "item"
  defp item_label("1"), do: "item"
  defp item_label(_count), do: "items"

  defp present?(nil), do: false
  defp present?(""), do: false
  defp present?(_value), do: true

  defp format_optional_datetime(nil), do: nil
  defp format_optional_datetime(""), do: nil

  defp format_optional_datetime(%DateTime{} = datetime),
    do: Calendar.strftime(datetime, "%b %-d, %Y at %-I:%M %p UTC")

  defp format_optional_datetime(value) when is_binary(value), do: value
  defp format_optional_datetime(value), do: to_string(value)

  defp format_optional_date(nil), do: nil
  defp format_optional_date(""), do: nil
  defp format_optional_date(%Date{} = date), do: Calendar.strftime(date, "%b %-d, %Y")

  defp format_optional_date(%DateTime{} = datetime),
    do: Calendar.strftime(datetime, "%b %-d, %Y")

  defp format_optional_date(value) when is_binary(value), do: value
  defp format_optional_date(value), do: to_string(value)

  defp paragraphs_html(text) do
    text
    |> to_string()
    |> String.split("\n", trim: false)
    |> Enum.map_join(fn
      "" -> "<br>"
      line -> p(line)
    end)
  end

  defp escape(nil), do: ""

  defp escape(text) when is_binary(text) do
    text
    |> String.replace("&", "&amp;")
    |> String.replace("<", "&lt;")
    |> String.replace(">", "&gt;")
    |> String.replace("\"", "&quot;")
  end

  defp escape(text), do: escape(to_string(text))

  defp footer_html(assigns) do
    unsubscribe_url = value(assigns, :unsubscribe_url)
    category = value(assigns, :email_category)

    unsubscribe =
      if unsubscribe_url && NotificationPreferences.footer_unsubscribe_category?(category) do
        """
        <p>
          <a href="#{escape(unsubscribe_url)}" style="color: #4b5563;">Unsubscribe from these emails</a>
        </p>
        """
      else
        ""
      end

    """
    <div style="margin-top: 32px; padding-top: 16px; border-top: 1px solid #e5e7eb; color: #6b7280; font-size: 12px;">
      <p>You received this email because you're a member of a Backfill workspace.</p>
      #{unsubscribe}
    </div>
    """
  end

  defp footer_text(assigns) do
    unsubscribe_url = value(assigns, :unsubscribe_url)
    category = value(assigns, :email_category)

    if unsubscribe_url && NotificationPreferences.footer_unsubscribe_category?(category) do
      """

      You received this email because you're a member of a Backfill workspace.
      Unsubscribe from these emails: #{unsubscribe_url}
      """
    else
      """

      You received this email because you're a member of a Backfill workspace.
      """
    end
  end

  defp apply_delivery_metadata(email, assigns) do
    category = value(assigns, :email_category)
    unsubscribe_url = value(assigns, :unsubscribe_url)

    email
    |> header("X-PM-Message-Stream", NotificationPreferences.stream_for(category))
    |> maybe_put_list_unsubscribe(category, unsubscribe_url)
  end

  defp maybe_put_list_unsubscribe(email, category, unsubscribe_url)
       when is_binary(unsubscribe_url) do
    if NotificationPreferences.one_click_unsubscribe_category?(category) do
      email
      |> header("List-Unsubscribe", "<#{unsubscribe_url}>")
      |> header("List-Unsubscribe-Post", "List-Unsubscribe=One-Click")
    else
      email
    end
  end

  defp maybe_put_list_unsubscribe(email, _category, _unsubscribe_url), do: email

  defp format_invoice_amount(nil, _), do: ""

  defp format_invoice_amount(amount, currency) do
    with {:ok, code} <- Currency.normalize_code(currency),
         {:ok, rounded} <- Currency.round(amount, code) do
      symbol =
        case code do
          "USD" -> "$"
          "EUR" -> "\u20AC"
          "GBP" -> "\u00A3"
          _ -> ""
        end

      "#{symbol}#{Decimal.to_string(rounded, :normal)} #{code}"
    else
      {:error, _error} -> "#{amount} Unknown currency"
    end
  rescue
    _ -> "#{amount}"
  end

  defp format_invoice_date(nil), do: ""
  defp format_invoice_date(%Date{} = date), do: Calendar.strftime(date, "%B %d, %Y")
  defp format_invoice_date(%DateTime{} = datetime), do: Calendar.strftime(datetime, "%B %d, %Y")
  defp format_invoice_date(value), do: format_optional_date(value) || ""
end
