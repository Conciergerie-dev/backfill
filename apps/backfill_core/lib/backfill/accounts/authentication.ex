# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Accounts.Authentication do
  @moduledoc "Native authentication, session revocation, and email-verified account recovery."
  require Ash.Query
  import Ecto.Query
  alias Backfill.{Accounts, MailDelivery, Repo}
  alias Backfill.Accounts.{User, UserToken}

  @session_days 30
  @reset_minutes 30

  def authenticate_password(email, password) when is_binary(email) do
    user = Accounts.get_user_by_email(String.trim(email))

    if User.valid_password?(user, password) && user.deactivated_at == nil &&
         user.confirmed_at != nil do
      accept_invites(user)
      {:ok, user}
    else
      {:error, :invalid_credentials}
    end
  end

  def authenticate_password(_, _), do: {:error, :invalid_credentials}

  def generate_session_token(%User{deactivated_at: nil} = user) do
    issue_token(user, "session")
  end

  def get_user_by_session_token(token) do
    case decode_token(token) do
      {:ok, hash} ->
        cutoff = DateTime.add(DateTime.utc_now(:second), -@session_days, :day)

        Repo.one(
          from(t in UserToken,
            join: u in User,
            on: u.id == t.user_id,
            where: t.token == ^hash and t.context == "session" and t.inserted_at > ^cutoff,
            where: is_nil(u.deactivated_at),
            select: %{u | authenticated_at: t.inserted_at}
          )
        )

      _ ->
        nil
    end
  end

  def delete_session_token(token) do
    with {:ok, hash} <- decode_token(token) do
      Repo.delete_all(from(t in UserToken, where: t.token == ^hash and t.context == "session"))
    end

    :ok
  end

  def revoke_user_sessions(user) do
    Repo.delete_all(from(t in UserToken, where: t.user_id == ^user.id))
    Phoenix.PubSub.broadcast(Backfill.PubSub, "user:#{user.id}", {:force_logout, user.id})
    :ok
  end

  def session_context(user, preferred_tenant_id) do
    with %User{deactivated_at: nil} <- user,
         {:ok, memberships} <- Accounts.list_tenant_users_for_user(user.id),
         memberships = Enum.filter(memberships, &(&1.invite_status == :accepted)),
         membership when not is_nil(membership) <-
           Enum.find(memberships, &(&1.tenant_id == preferred_tenant_id)) ||
             Enum.find(memberships, &(&1.tenant_id == user.default_tenant_id)) ||
             List.first(memberships) do
      {:ok, user, membership.tenant, membership}
    else
      _ -> :error
    end
  end

  def deliver_password_reset(email, url_fun) when is_binary(email) do
    if Backfill.MailDelivery.configured?() do
      deliver_configured_password_reset(email, url_fun)
    else
      {:error, :mail_not_configured}
    end
  end

  defp deliver_configured_password_reset(email, url_fun) do
    case ensure_invited_user(String.trim(email)) do
      %User{deactivated_at: nil} = user ->
        token = issue_token(user, "reset_password")

        deliver(
          user.email,
          "Set your Backfill password",
          "Set or reset your password using the link below. It expires in 30 minutes.\n\n#{url_fun.(token)}\n\nIf you did not request this, ignore this email."
        )

      _ ->
        :ok
    end
  end

  def reset_password(token, attrs) do
    case decode_token(token) do
      {:ok, hash} ->
        Repo.transact(fn ->
          reset_password_transaction(hash, attrs)
        end)
        |> then(fn
          {:ok, user} = result ->
            Phoenix.PubSub.broadcast(Backfill.PubSub, "user:#{user.id}", {:force_logout, user.id})
            result

          error ->
            error
        end)

      _ ->
        {:error, :invalid_token}
    end
  end

  defp reset_password_transaction(hash, attrs) do
    cutoff = DateTime.add(DateTime.utc_now(:second), -@reset_minutes, :minute)
    # Lock the user first so concurrent reset requests cannot both succeed.
    user =
      Repo.one(
        from(u in User,
          join: t in UserToken,
          on: u.id == t.user_id,
          where: t.token == ^hash and t.context == "reset_password" and t.inserted_at > ^cutoff,
          where: is_nil(u.deactivated_at) and t.sent_to == u.email,
          select: u,
          lock: fragment("FOR UPDATE OF ?", u)
        )
      )

    with %User{} <- user,
         %UserToken{} <- Repo.get_by(UserToken, token: hash, context: "reset_password"),
         {:ok, updated} <-
           user
           |> User.password_changeset(attrs)
           |> Ecto.Changeset.put_change(:confirmed_at, DateTime.utc_now(:second))
           |> Repo.update() do
      Repo.delete_all(from(t in UserToken, where: t.user_id == ^user.id))
      accept_invites(updated)
      {:ok, updated}
    else
      nil -> {:error, :invalid_token}
      error -> error
    end
  end

  def ensure_invited_user(email) do
    Accounts.get_user_by_email(email) ||
      if pending_invites(email) != [] do
        case %User{} |> User.registration_changeset(%{email: email}) |> Repo.insert() do
          {:ok, user} -> user
          _ -> Accounts.get_user_by_email(email)
        end
      end
  end

  defp accept_invites(user) do
    Enum.each(pending_invites(user.email), fn invite ->
      Accounts.accept_verified_invitation(invite, user)
    end)
  end

  defp pending_invites(email) do
    Repo.with_cross_tenant_lookup(fn ->
      Backfill.Resources.TenantUser
      |> Ash.Query.filter(invite_status == :pending and invited_email == ^String.downcase(email))
      |> Ash.read!(authorize?: false)
    end)
  end

  def deliver(email, subject, body) do
    Swoosh.Email.new()
    |> Swoosh.Email.to(email)
    |> MailDelivery.put_sender("Backfill")
    |> Swoosh.Email.subject(subject)
    |> Swoosh.Email.text_body(body)
    |> MailDelivery.deliver()
  end

  defp issue_token(user, context) do
    token = :crypto.strong_rand_bytes(32)

    Repo.insert!(%UserToken{
      user_id: user.id,
      token: :crypto.hash(:sha256, token),
      context: context,
      sent_to: user.email
    })

    Base.url_encode64(token, padding: false)
  end

  defp decode_token(token) when is_binary(token) and byte_size(token) == 43 do
    with {:ok, raw} <- Base.url_decode64(token, padding: false),
         true <- byte_size(raw) == 32 do
      {:ok, :crypto.hash(:sha256, raw)}
    else
      _ -> :error
    end
  end

  defp decode_token(_), do: :error
end
