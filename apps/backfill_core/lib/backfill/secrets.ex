# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Secrets do
  @moduledoc """
  Context for managing tenant secrets with envelope encryption.

  Secrets are stored in the `tenant_secrets` table with Cloak encryption.
  Multiple secrets can be grouped under a single `ref` UUID, which is
  referenced from `tenant_connections.secret_ref`.

  ## Usage

      # Create a secret
      {:ok, secret} = Secrets.create_secret(%{
        tenant_id: tenant.id,
        connector: "stripe",
        name: "stripe.main.webhook_secret",
        ref: secret_ref_uuid,
        encrypted_value: "whsec_abc123"
      })

      # Retrieve secret by ref + name
      secret = Secrets.get_by_ref(tenant, secret_ref_uuid, "stripe.main.webhook_secret")
      secret.decrypted_value
      # => "whsec_abc123"

      # Retrieve all secrets for a ref
      secrets = Secrets.list_by_ref(tenant, secret_ref_uuid)

      # Update a secret (rotation)
      {:ok, updated} = Secrets.update_secret(secret, %{
        encrypted_value: "whsec_new123",
        rotated_at: DateTime.utc_now()
      })
  """

  @behaviour Backfill.Secrets.Behaviour
  alias Backfill.Domains.Platform
  alias Backfill.Resources.{Tenant, TenantSecret}
  require Ash.Query

  @doc """
  Creates a new tenant secret with automatic encryption.

  ## Parameters

  - `attrs` - Map with keys:
    - `:tenant_id` (required) - Tenant UUID
    - `:connector` (required) - Connector name (e.g., "stripe")
    - `:name` (required) - Secret name (e.g., "stripe.main.webhook_secret")
    - `:ref` (optional) - Reference UUID to group secrets
    - `:encrypted_value` (required) - Value to encrypt
    - `:key_id` (optional) - KMS key ID for envelope encryption

  ## Examples

      {:ok, secret} = Secrets.create_secret(%{
        tenant_id: tenant.id,
        connector: "stripe",
        name: "webhook_secret",
        ref: Ecto.UUID.generate(),
        encrypted_value: "whsec_abc123"
      })
  """
  @spec create_secret(map(), keyword()) :: {:ok, TenantSecret.t()} | {:error, Ash.Error.t()}
  def create_secret(attrs, opts \\ []) do
    tenant_id = Map.fetch!(attrs, :tenant_id)
    # Remove tenant_id from attrs since it's passed via tenant option
    attrs = Map.delete(attrs, :tenant_id)

    Platform.create_secret(attrs, secret_opts(tenant_id, opts))
  end

  @doc """
  Retrieves a secret by tenant, ref, and name.

  This is the primary lookup pattern for connector secrets.

  ## Examples

      secret = Secrets.get_by_ref(tenant, secret_ref, "webhook_secret")
      secret.encrypted_value  # Automatically decrypted by Cloak
  """
  @spec get_by_ref(Tenant.t(), String.t() | nil, String.t()) :: TenantSecret.t() | nil
  def get_by_ref(_tenant, nil, _name), do: nil

  def get_by_ref(%Tenant{id: tenant_id}, ref, name)
      when is_binary(ref) and is_binary(name) do
    # Ash query filter doesn't automatically cast keyword list filters,
    # so we manually cast if needed or use the query macro correctly
    case fetch_active_secret([ref: ref, name: name], tenant_id) do
      {:ok, secret} -> secret
      _ -> nil
    end
  end

  @doc """
  Retrieves a secret by tenant, connector, and name (legacy pattern).

  This supports the old lookup pattern before `ref` was added.

  ## Examples

      secret = Secrets.get_by_name(tenant, "stripe", "webhook_secret")
  """
  @spec get_by_name(Tenant.t(), String.t(), String.t()) :: TenantSecret.t() | nil
  def get_by_name(%Tenant{id: tenant_id}, connector, name)
      when is_binary(connector) and is_binary(name) do
    case fetch_active_secret([connector: connector, name: name], tenant_id) do
      {:ok, secret} -> secret
      _ -> nil
    end
  end

  @doc """
  Lists all secrets for a given ref.

  Useful for retrieving all secrets associated with a connection.

  ## Examples

      secrets = Secrets.list_by_ref(tenant, secret_ref)
      Enum.each(secrets, fn secret ->
        IO.puts "\#{secret.name}: \#{secret.encrypted_value}"
      end)
  """
  @spec list_by_ref(Tenant.t(), String.t()) :: [TenantSecret.t()]
  def list_by_ref(%Tenant{id: tenant_id}, ref) when is_binary(ref) do
    require Ash.Query

    TenantSecret
    |> Ash.Query.for_read(:read, %{})
    |> Ash.Query.filter(ref == ^ref and is_nil(revoked_at))
    |> Ash.read(tenant: tenant_id)
    |> case do
      {:ok, secrets} -> secrets
      {:error, _} -> []
    end
  end

  @doc """
  Retrieves an active extension-scoped secret value.

  Extension secrets are scoped by `tenant_id`, `extension_id` stored in
  `tenant_secrets.ref`, and an extension-local secret name.
  """
  @spec get_extension_secret(String.t(), String.t(), String.t()) :: String.t() | nil
  def get_extension_secret(tenant_id, extension_id, name)
      when is_binary(tenant_id) and is_binary(extension_id) and is_binary(name) do
    case fetch_extension_secret(tenant_id, extension_id, name) do
      {:ok, %TenantSecret{} = secret} -> secret.encrypted_value
      _ -> nil
    end
  end

  @doc """
  Creates or updates an active extension-scoped secret.

  Existing active rows are updated in-place. Revoked rows are preserved for
  history and a new active row is created when no active row exists.
  """
  @spec put_extension_secret(String.t(), String.t(), String.t(), String.t(), String.t()) ::
          {:ok, TenantSecret.t()} | {:error, Ash.Error.t()}
  def put_extension_secret(tenant_id, extension_id, extension_key, name, value)
      when is_binary(tenant_id) and is_binary(extension_id) and is_binary(extension_key) and
             is_binary(name) and is_binary(value) do
    case fetch_extension_secret(tenant_id, extension_id, name) do
      {:ok, %TenantSecret{} = secret} ->
        update_secret(secret, %{encrypted_value: value}, authorize?: false)

      _ ->
        create_secret(
          %{
            tenant_id: tenant_id,
            connector: extension_connector(extension_key),
            name: name,
            ref: extension_id,
            encrypted_value: value
          },
          authorize?: false
        )
    end
  end

  @doc """
  Revokes an active extension-scoped secret.
  """
  @spec delete_extension_secret(String.t(), String.t(), String.t()) ::
          {:ok, boolean()} | {:error, Ash.Error.t()}
  def delete_extension_secret(tenant_id, extension_id, name)
      when is_binary(tenant_id) and is_binary(extension_id) and is_binary(name) do
    case fetch_extension_secret(tenant_id, extension_id, name) do
      {:ok, %TenantSecret{} = secret} ->
        case revoke_secret(secret) do
          {:ok, _secret} -> {:ok, true}
          {:error, _} = error -> error
        end

      _ ->
        {:ok, false}
    end
  end

  @doc """
  Returns true when an active extension-scoped secret exists.
  """
  @spec extension_secret_exists?(String.t(), String.t(), String.t()) :: boolean()
  def extension_secret_exists?(tenant_id, extension_id, name)
      when is_binary(tenant_id) and is_binary(extension_id) and is_binary(name) do
    match?({:ok, %TenantSecret{}}, fetch_extension_secret(tenant_id, extension_id, name))
  end

  @doc """
  Lists active extension-scoped secret names.
  """
  @spec list_extension_secret_names(String.t(), String.t()) :: [String.t()]
  def list_extension_secret_names(tenant_id, extension_id)
      when is_binary(tenant_id) and is_binary(extension_id) do
    TenantSecret
    |> Ash.Query.for_read(:read, %{})
    |> Ash.Query.filter(
      ref == ^extension_id and is_nil(revoked_at) and like(connector, "extension:%")
    )
    |> Ash.read(tenant: tenant_id, authorize?: false)
    |> case do
      {:ok, secrets} ->
        secrets
        |> Enum.map(& &1.name)
        |> Enum.uniq()
        |> Enum.sort()

      {:error, _} ->
        []
    end
  end

  @doc """
  Updates a secret.

  Commonly used for secret rotation. When rotating, set:
  - `encrypted_value` to the new value
  - `rotated_at` to current timestamp

  ## Examples

      {:ok, updated} = Secrets.update_secret(secret, %{
        encrypted_value: "new_secret_value",
        rotated_at: DateTime.utc_now()
      })
  """
  @spec update_secret(TenantSecret.t(), map(), keyword()) ::
          {:ok, TenantSecret.t()} | {:error, Ash.Error.t()}
  def update_secret(secret, attrs, opts \\ []) do
    Platform.update_secret(secret, attrs, secret_opts(secret.tenant_id, opts))
  end

  @doc """
  Revokes a secret.

  Sets `revoked_at` timestamp. Revoked secrets are excluded from queries.

  ## Examples

      {:ok, revoked} = Secrets.revoke_secret(secret)
  """
  @spec revoke_secret(TenantSecret.t()) :: {:ok, TenantSecret.t()} | {:error, Ash.Error.t()}
  def revoke_secret(secret) do
    update_secret(secret, %{revoked_at: DateTime.utc_now()})
  end

  @doc """
  Deletes a secret permanently.

  Warning: This is irreversible. Consider using `revoke_secret/1` instead
  for audit trail preservation.

  ## Examples

      {:ok, deleted} = Secrets.delete_secret(secret)
  """
  @spec delete_secret(TenantSecret.t()) :: {:ok, TenantSecret.t()} | {:error, Ash.Error.t()}
  def delete_secret(secret) do
    Platform.destroy_secret(secret, tenant: secret.tenant_id)
  end

  @doc """
  Rotates a secret by creating a new one and marking the old one as rotated.

  The old secret remains in the database for audit purposes but is marked
  with `rotated_at` timestamp.

  ## Examples

      {:ok, new_secret} = Secrets.rotate_secret(old_secret, "new_value")
  """
  @spec rotate_secret(TenantSecret.t(), String.t()) ::
          {:ok, TenantSecret.t()} | {:error, Ash.Error.t()}
  def rotate_secret(old_secret, new_value) do
    # Mark old secret as rotated
    {:ok, _} = update_secret(old_secret, %{rotated_at: DateTime.utc_now()})

    # Create new secret with same metadata
    create_secret(%{
      tenant_id: old_secret.tenant_id,
      connector: old_secret.connector,
      name: old_secret.name,
      ref: old_secret.ref,
      encrypted_value: new_value,
      key_id: old_secret.key_id
    })
  end

  defp fetch_active_secret(filters, tenant_id) do
    query = build_secret_query(filters)

    Platform.list_secrets(query: query, tenant: tenant_id)
    |> extract_first_secret()
  end

  defp build_secret_query(ref: ref, name: name) do
    TenantSecret
    |> Ash.Query.for_read(:read, %{})
    |> Ash.Query.filter(ref == ^ref and name == ^name and is_nil(revoked_at))
    |> Ash.Query.limit(1)
  end

  defp build_secret_query(connector: connector, name: name) do
    TenantSecret
    |> Ash.Query.for_read(:read, %{})
    |> Ash.Query.filter(connector == ^connector and name == ^name and is_nil(revoked_at))
    |> Ash.Query.limit(1)
  end

  defp fetch_extension_secret(tenant_id, extension_id, name) do
    TenantSecret
    |> Ash.Query.for_read(:read, %{})
    |> Ash.Query.filter(
      ref == ^extension_id and name == ^name and is_nil(revoked_at) and
        like(connector, "extension:%")
    )
    |> Ash.Query.limit(1)
    |> Ash.read(tenant: tenant_id, authorize?: false)
    |> extract_first_secret()
  end

  defp extension_connector(extension_key), do: "extension:#{extension_key}"

  defp secret_opts(tenant_id, opts) do
    opts
    |> Keyword.take([:actor, :authorize?])
    |> Keyword.put_new(:authorize?, false)
    |> Keyword.put(:tenant, tenant_id)
  end

  defp extract_first_secret({:ok, [secret | _]}), do: {:ok, secret}
  defp extract_first_secret({:ok, []}), do: {:ok, nil}
  defp extract_first_secret(error), do: error
end
