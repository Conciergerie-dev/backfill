# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.EmailUnsubscribeController do
  @moduledoc """
  Public signed-token unsubscribe endpoint for notification emails.
  """
  use BackfillWeb, :controller

  alias Backfill.NotificationPreferences

  # page_html/5 escapes the verified token before including it in the form.
  # sobelow_skip ["XSS.HTML"]
  def show(conn, %{"token" => token}) do
    case NotificationPreferences.verify_unsubscribe_token(token) do
      {:ok, %{category: category}} ->
        conn
        |> put_resp_header("cache-control", "no-store")
        |> html(confirmation_html(category, token))

      {:error, _reason} ->
        invalid_token(conn)
    end
  end

  def show(conn, _params) do
    invalid_token(conn)
  end

  def create(conn, %{"token" => token}) do
    unsubscribe(conn, token)
  end

  def create(conn, _params) do
    invalid_token(conn)
  end

  # page_html/5 escapes every interpolated value before returning markup.
  # sobelow_skip ["XSS.HTML"]
  defp unsubscribe(conn, token) do
    with {:ok, %{category: category}} <- NotificationPreferences.verify_unsubscribe_token(token),
         {:ok, _preference} <- NotificationPreferences.unsubscribe_with_token(token) do
      conn
      |> html(success_html(category))
    else
      {:error, _reason} ->
        invalid_token(conn)
    end
  end

  # invalid_html/0 contains only static markup escaped by page_html/5.
  # sobelow_skip ["XSS.HTML"]
  defp invalid_token(conn) do
    conn
    |> put_status(:bad_request)
    |> html(invalid_html())
  end

  defp success_html(category) do
    category_label =
      category
      |> Atom.to_string()
      |> String.replace("_", " ")

    page_html(
      "You're unsubscribed",
      "You will no longer receive #{category_label} emails from Backfill.",
      "Manage all notification preferences",
      "/account"
    )
  end

  defp confirmation_html(category, token) do
    category_label = category |> Atom.to_string() |> String.replace("_", " ")

    page_html(
      "Unsubscribe from #{category_label} emails?",
      "Confirm below to stop these emails. Your preferences have not changed yet.",
      "Manage all notification preferences",
      "/account",
      token
    )
  end

  defp invalid_html do
    page_html(
      "This unsubscribe link is no longer valid",
      "The link may have expired or already been replaced.",
      "Open Backfill",
      "/"
    )
  end

  defp page_html(title, body, link_label, link_path, token \\ nil) do
    confirmation =
      if token do
        """
        <form id="unsubscribe-confirmation" method="post" action="/email/unsubscribe">
          <input type="hidden" name="token" value="#{escape(token)}">
          <button type="submit">Unsubscribe</button>
        </form>
        """
      else
        ""
      end

    """
    <!DOCTYPE html>
    <html>
    <head>
      <meta charset="utf-8">
      <meta name="viewport" content="width=device-width, initial-scale=1">
      <title>#{escape(title)} · Backfill</title>
    </head>
    <body style="font-family: -apple-system, BlinkMacSystemFont, 'Segoe UI', Roboto, sans-serif; color: #1a1a1a; max-width: 560px; margin: 64px auto; padding: 0 24px;">
      <main>
        <h1 style="font-size: 28px; margin: 0 0 12px;">#{escape(title)}</h1>
        <p style="font-size: 16px; line-height: 1.5; color: #4b5563; margin: 0 0 24px;">#{escape(body)}</p>
        #{confirmation}
        <a href="#{escape(link_path)}" style="display: inline-block; padding: 10px 16px; border: 1px solid #d1d5db; border-radius: 8px; color: #111827; text-decoration: none;">#{escape(link_label)}</a>
      </main>
    </body>
    </html>
    """
  end

  defp escape(text) do
    text
    |> to_string()
    |> Phoenix.HTML.html_escape()
    |> Phoenix.HTML.safe_to_string()
  end
end
