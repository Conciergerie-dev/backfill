# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.UserSessionController do
  use BackfillWeb, :controller
  alias Backfill.Accounts.Authentication
  alias Backfill.Accounts.TOTP
  alias BackfillWeb.AuthReturnTo
  alias BackfillWeb.Plugs.RateLimit
  alias BackfillWeb.TenantResolver

  def signup_disabled(conn, _params) do
    if conn.assigns[:current_user] do
      redirect(conn, to: "/dashboard")
    else
      conn
      |> put_flash(
        :info,
        "Ask your Backfill admin for access, or log in with an existing account."
      )
      |> redirect(to: "/log-in")
    end
  end

  def create(conn, %{"user" => %{"email" => email, "password" => password}} = params) do
    with :ok <- check_email_rate(email),
         {:ok, user} <- Authentication.authenticate_password(email, password) do
      log_in(conn, user, params)
    else
      _ -> conn |> put_flash(:error, "Invalid email or password.") |> redirect(to: "/log-in")
    end
  end

  def create(conn, _), do: conn |> put_status(400) |> text("Invalid login request")

  def request_reset(conn, %{"user" => %{"email" => email}}) when is_binary(email) do
    result =
      if check_email_rate(email) == :ok do
        Authentication.deliver_password_reset(
          email,
          &(BackfillWeb.Endpoint.url() <> "/reset-password/" <> &1)
        )
      end

    message =
      case result do
        {:error, :mail_not_configured} ->
          "Email delivery is not configured. Ask your Backfill admin to restore access."

        _ ->
          "If this email has an account, password setup instructions are on their way."
      end

    conn
    |> put_flash(:info, message)
    |> redirect(to: "/reset-password")
  end

  def request_reset(conn, _), do: conn |> put_status(400) |> text("Invalid request")

  def reset_password(conn, %{"token" => token, "user" => attrs}) do
    case Authentication.reset_password(token, attrs) do
      {:ok, _user} ->
        conn
        |> configure_session(renew: true)
        |> clear_session()
        |> put_flash(:info, "Password saved. Please log in.")
        |> redirect(to: "/log-in")

      {:error, %Ecto.Changeset{}} ->
        conn
        |> put_flash(
          :error,
          "Use at least 12 characters, at most 72 bytes, and enter the same password twice."
        )
        |> redirect(to: "/reset-password/" <> URI.encode(token))

      _ ->
        conn
        |> put_flash(:error, "This link is invalid or expired. Request a new one.")
        |> redirect(to: "/reset-password")
    end
  end

  def delete(conn, _) do
    Authentication.delete_session_token(get_session(conn, :user_token))

    if live_socket_id = get_session(conn, :live_socket_id) do
      BackfillWeb.Endpoint.broadcast(live_socket_id, "disconnect", %{})
    end

    conn |> configure_session(renew: true) |> clear_session() |> redirect(to: "/log-in")
  end

  defp log_in(conn, user, params) do
    if user.totp_enabled do
      return_to =
        AuthReturnTo.safe_path(params["return_to"]) ||
          AuthReturnTo.safe_path(get_session(conn, :return_to))

      Authentication.delete_session_token(get_session(conn, :user_token))

      conn
      |> configure_session(renew: true)
      |> clear_session()
      |> put_session(:pending_mfa, %{
        user_id: user.id,
        created_at: System.system_time(:second),
        return_to: return_to
      })
      |> redirect(to: "/two-factor")
    else
      finish_login(conn, user, params)
    end
  end

  def verify_mfa(conn, %{"user" => %{"code" => code}}) do
    with %{user_id: id, created_at: at} = pending <- get_session(conn, :pending_mfa),
         true <- (System.system_time(:second) - at) in 0..300,
         :ok <- RateLimit.check({:mfa, id}, 5, 5 * 60_000),
         %Backfill.Accounts.User{} = user <- Backfill.Accounts.get_user(id),
         {:ok, user} <- TOTP.verify(user, code) do
      finish_login(delete_session(conn, :pending_mfa), user, %{"return_to" => pending.return_to})
    else
      _ ->
        conn
        |> put_flash(:error, "Invalid code or expired challenge.")
        |> redirect(to: "/two-factor")
    end
  end

  defp finish_login(conn, user, params) do
    case TenantResolver.session_context(user, nil) do
      {:ok, user, tenant, _membership} ->
        {conn, path} =
          AuthReturnTo.take_after_login(
            conn,
            params,
            if(tenant.onboarding_completed_at, do: "/dashboard", else: "/onboarding")
          )

        Authentication.delete_session_token(get_session(conn, :user_token))
        token = Authentication.generate_session_token(user)
        Plug.CSRFProtection.delete_csrf_token()

        conn
        |> configure_session(renew: true)
        |> clear_session()
        |> put_session(:user_token, token)
        |> put_session(:live_socket_id, "users_sessions:" <> token)
        |> redirect(to: path)

      _ ->
        conn
        |> put_flash(:error, "Your account has no active company membership.")
        |> redirect(to: "/log-in")
    end
  end

  defp check_email_rate(email) when is_binary(email) do
    hash = :crypto.hash(:sha256, email |> String.trim() |> String.downcase())
    RateLimit.check({:native_auth_email, hash}, 10, 5 * 60_000)
  end

  defp check_email_rate(_), do: {:error, :invalid_email}
end
