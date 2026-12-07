# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Accounts.OperatorAccess do
  @moduledoc """
  Instance-local owner provisioning and recovery. Never expose these operations
  through a controller or LiveView: possession of instance access is the authority.
  """

  import Ecto.Query

  alias Backfill.Accounts.{User, UserToken}
  alias Backfill.Domains.Platform
  alias Backfill.{Repo, Tenants}

  @doc "Creates the first owner and company atomically, only on an empty instance."
  def bootstrap(attrs) do
    Repo.transact(fn ->
      # Serialize setup against both other operators and ordinary account/company
      # creation. An advisory lock alone would not exclude those other writers.
      Repo.query!("LOCK TABLE users, tenants IN SHARE ROW EXCLUSIVE MODE")

      occupied? =
        Repo.with_cross_tenant_lookup(fn ->
          Repo.exists?(User) or Repo.exists?(from(t in "tenants", select: t.id))
        end)

      if occupied? do
        {:error, :instance_already_initialized}
      else
        create_owner(attrs)
      end
    end)
  end

  defp create_owner(attrs) do
    tenant_id = Ecto.UUID.generate()
    company = Map.get(attrs, :company_name, "")

    changeset =
      %User{}
      |> User.registration_changeset(Map.take(attrs, [:email, :first_name, :last_name]))
      |> User.password_changeset(Map.take(attrs, [:password, :password_confirmation]))
      |> Ecto.Changeset.change(
        confirmed_at: DateTime.utc_now(:second),
        is_system_admin: true
      )

    with {:ok, user} <- Repo.insert(changeset),
         {:ok, tenant} <-
           Platform.create_tenant(
             %{
               id: tenant_id,
               name: company,
               slug: Tenants.unique_slugify(company),
               email: user.email,
               onboarding_step: :welcome
             },
             tenant: tenant_id,
             authorize?: false
           ),
         {:ok, user} <-
           user |> Ecto.Changeset.change(default_tenant_id: tenant_id) |> Repo.update(),
         {:ok, membership} <-
           Platform.create_tenant_user(
             %{user_id: user.id, tenant_id: tenant_id, role: :admin},
             tenant: tenant_id,
             authorize?: false
           ) do
      {:ok, %{user: user, tenant: tenant, tenant_user: membership}}
    end
  end

  @doc """
  Establishes a password on an existing active identity and revokes all tokens.
  TOTP remains enabled unless the operator explicitly passes `reset_totp?: true`.
  Does not reactivate deactivated users or change memberships/roles.
  """
  def recover(email, attrs, opts \\ []) do
    Repo.transact(fn ->
      user = Repo.one(from(u in User, where: u.email == ^email, lock: "FOR UPDATE"))

      recover_user(user, attrs, opts)
    end)
    |> tap(fn
      {:ok, user} ->
        Phoenix.PubSub.broadcast(Backfill.PubSub, "user:#{user.id}", {:force_logout, user.id})

      _ ->
        :ok
    end)
  end

  defp recover_user(%User{deactivated_at: nil} = user, attrs, opts) do
    changeset =
      user
      |> User.password_changeset(attrs)
      |> Ecto.Changeset.put_change(:confirmed_at, DateTime.utc_now(:second))

    changeset =
      if Keyword.get(opts, :reset_totp?, false) do
        Ecto.Changeset.change(changeset,
          totp_enabled: false,
          totp_secret: nil,
          totp_last_counter: nil
        )
      else
        changeset
      end

    with {:ok, updated} <- Repo.update(changeset) do
      Repo.delete_all(from(t in UserToken, where: t.user_id == ^user.id))
      {:ok, updated}
    end
  end

  defp recover_user(_user, _attrs, _opts), do: {:error, :active_user_not_found}
end
