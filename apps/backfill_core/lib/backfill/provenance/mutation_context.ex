# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.MutationContext do
  @moduledoc """
  Trusted, host-authored context for a logical ledger mutation group.

  Canonical payloads never deserialize into this struct. Ingress adapters use
  the typed constructors and pass the resulting context beside payload data.
  """

  alias Backfill.Actor
  alias Backfill.Provenance.Digest

  @actor_group_kinds [:ui, :api, :mcp]
  @single_command_group_kinds [
    :ui,
    :api,
    :mcp,
    :webhook,
    :system,
    :repair
  ]

  @enforce_keys [
    :id,
    :tenant_id,
    :group_kind,
    :initiator_kind,
    :executor_kind,
    :executor_version,
    :executor_digest,
    :idempotency_scope,
    :idempotency_key,
    :accepted_at
  ]
  defstruct @enforce_keys ++
              [
                :initiator_id,
                :actor_id,
                :executor_id,
                :connector_key,
                :connector_connection_id,
                :canonical_connection_id,
                :extension_id,
                :extension_version_id,
                :extension_digest,
                :import_job_id,
                :sync_run_id,
                :stream,
                :ingress_event_id,
                :provider,
                :provider_account_id,
                :provider_event_id,
                :provider_event_version,
                :correlation_id,
                :parent_group_id,
                :root_group_id,
                :incident_id,
                schema_version: 1
              ]

  @opaque t :: %__MODULE__{}

  @doc "Builds trusted context for an authenticated UI, API, or MCP command."
  @spec for_actor(Actor.t(), :ui | :api | :mcp, keyword()) :: t()
  def for_actor(%Actor{} = actor, group_kind, opts) when group_kind in @actor_group_kinds do
    {tenant_id, initiator_kind, initiator_id, actor_id} = actor_identity!(actor)

    new!(%{
      id: Keyword.get(opts, :id, Ecto.UUID.generate()),
      tenant_id: tenant_id,
      group_kind: group_kind,
      initiator_kind: initiator_kind,
      initiator_id: initiator_id,
      actor_id: actor_id,
      executor_kind: group_kind,
      executor_id: Keyword.get(opts, :executor_id),
      executor_version: Keyword.fetch!(opts, :executor_version),
      executor_digest: Keyword.fetch!(opts, :executor_digest),
      idempotency_scope: Keyword.fetch!(opts, :idempotency_scope),
      idempotency_key: Keyword.fetch!(opts, :idempotency_key),
      correlation_id: Keyword.get(opts, :correlation_id),
      accepted_at: Keyword.get(opts, :accepted_at, DateTime.utc_now())
    })
  end

  @doc "Builds trusted context for a user/API-initiated company or CSV import."
  @spec for_import(Actor.t(), keyword()) :: t()
  def for_import(%Actor{} = actor, opts) do
    {tenant_id, initiator_kind, initiator_id, actor_id} = actor_identity!(actor)

    new!(%{
      id: Keyword.get(opts, :id, Ecto.UUID.generate()),
      tenant_id: tenant_id,
      group_kind: :import,
      initiator_kind: initiator_kind,
      initiator_id: initiator_id,
      actor_id: actor_id,
      executor_kind: :import,
      executor_id: Keyword.fetch!(opts, :executor_id),
      executor_version: Keyword.fetch!(opts, :executor_version),
      executor_digest: Keyword.fetch!(opts, :executor_digest),
      import_job_id: Keyword.fetch!(opts, :import_job_id),
      idempotency_scope: Keyword.fetch!(opts, :idempotency_scope),
      idempotency_key: Keyword.fetch!(opts, :idempotency_key),
      correlation_id: Keyword.get(opts, :correlation_id),
      accepted_at: Keyword.get(opts, :accepted_at, DateTime.utc_now())
    })
  end

  @doc "Builds trusted context for a verified provider webhook delivery."
  @spec for_webhook(Ecto.UUID.t(), keyword()) :: t()
  def for_webhook(tenant_id, opts) do
    provider = Keyword.fetch!(opts, :provider)
    provider_account_id = Keyword.get(opts, :provider_account_id)

    new!(%{
      id: Keyword.get(opts, :id, Ecto.UUID.generate()),
      tenant_id: tenant_id,
      group_kind: :webhook,
      initiator_kind: :provider,
      initiator_id: provider_account_id || provider,
      executor_kind: :webhook,
      executor_id: Keyword.fetch!(opts, :executor_id),
      executor_version: Keyword.fetch!(opts, :executor_version),
      executor_digest: Keyword.fetch!(opts, :executor_digest),
      connector_key: Keyword.get(opts, :connector_key),
      connector_connection_id: Keyword.get(opts, :connector_connection_id),
      ingress_event_id: Keyword.fetch!(opts, :ingress_event_id),
      provider: provider,
      provider_account_id: provider_account_id,
      provider_event_id: Keyword.get(opts, :provider_event_id),
      provider_event_version: Keyword.get(opts, :provider_event_version),
      idempotency_scope: Keyword.fetch!(opts, :idempotency_scope),
      idempotency_key: Keyword.fetch!(opts, :idempotency_key),
      correlation_id: Keyword.get(opts, :correlation_id),
      accepted_at: Keyword.get(opts, :accepted_at, DateTime.utc_now())
    })
  end

  @doc "Builds trusted context for an internal worker or maintenance command."
  @spec for_system(Ecto.UUID.t(), keyword()) :: t()
  def for_system(tenant_id, opts) do
    new!(%{
      id: Keyword.get(opts, :id, Ecto.UUID.generate()),
      tenant_id: tenant_id,
      group_kind: :system,
      initiator_kind: :system,
      initiator_id: Keyword.get(opts, :initiator_id),
      executor_kind: :system,
      executor_id: Keyword.fetch!(opts, :executor_id),
      executor_version: Keyword.fetch!(opts, :executor_version),
      executor_digest: Keyword.fetch!(opts, :executor_digest),
      idempotency_scope: Keyword.fetch!(opts, :idempotency_scope),
      idempotency_key: Keyword.fetch!(opts, :idempotency_key),
      correlation_id: Keyword.get(opts, :correlation_id),
      parent_group_id: Keyword.get(opts, :parent_group_id),
      root_group_id: Keyword.get(opts, :root_group_id),
      incident_id: Keyword.get(opts, :incident_id),
      accepted_at: Keyword.get(opts, :accepted_at, DateTime.utc_now())
    })
  end

  @doc "Builds trusted context for an approved, same-database forward correction."
  @spec for_repair(Actor.t(), keyword()) :: t()
  def for_repair(%Actor{} = actor, opts) do
    tenant_id = Actor.tenant_id(actor) || raise ArgumentError, "actor tenant is required"
    actor_id = Actor.user_id(actor) || raise ArgumentError, "repair approver is required"

    new!(%{
      id: Keyword.get(opts, :id, Ecto.UUID.generate()),
      tenant_id: tenant_id,
      group_kind: :repair,
      initiator_kind: :user,
      initiator_id: actor_id,
      actor_id: actor_id,
      executor_kind: :repair,
      executor_id: Keyword.fetch!(opts, :executor_id),
      executor_version: Keyword.fetch!(opts, :executor_version),
      executor_digest: Keyword.fetch!(opts, :executor_digest),
      idempotency_scope: Keyword.fetch!(opts, :idempotency_scope),
      idempotency_key: Keyword.fetch!(opts, :idempotency_key),
      correlation_id: Keyword.get(opts, :correlation_id),
      incident_id: Keyword.fetch!(opts, :incident_id),
      accepted_at: Keyword.get(opts, :accepted_at, DateTime.utc_now())
    })
  end

  @doc "Returns persistence attributes plus their server-calculated origin digest."
  @spec to_group_attributes(t()) :: map()
  def to_group_attributes(%__MODULE__{} = context) do
    {idempotency_scope, idempotency_key_hash} =
      Digest.idempotency(context.idempotency_scope, context.idempotency_key)

    attrs =
      context
      |> Map.from_struct()
      |> Map.delete(:idempotency_key)
      |> Map.put(:idempotency_scope, idempotency_scope)
      |> Map.put(:idempotency_key_hash, idempotency_key_hash)

    request_digest = Digest.group_request(attrs)

    attrs
    |> Map.put(:request_digest, request_digest)
    |> Map.put(:request_digest_codec_version, Digest.group_version())
    |> Map.put(:origin_digest_codec_version, Digest.group_version())
    |> then(&Map.put(&1, :origin_digest, Digest.group_origin(&1)))
  end

  @doc "Returns whether the group kind represents one command with one event."
  @spec single_command?(t()) :: boolean()
  def single_command?(%__MODULE__{group_kind: group_kind}) do
    group_kind in @single_command_group_kinds
  end

  @doc "Admits only supported ingress and executor kinds for new ledger writes."
  @spec validate_write(t()) :: :ok | {:error, :provenance_ingress_not_supported}
  def validate_write(%__MODULE__{group_kind: kind, executor_kind: executor})
      when kind in [:ui, :api, :mcp, :import, :webhook, :system, :repair] and
             executor in [:ui, :api, :mcp, :import, :webhook, :system, :repair],
      do: :ok

  def validate_write(%__MODULE__{}), do: {:error, :provenance_ingress_not_supported}

  @doc "Validates that a supplied Ash actor is the principal captured by this context."
  @spec validate_actor(t(), Actor.t() | nil) :: :ok | {:error, atom()}
  def validate_actor(%__MODULE__{group_kind: kind} = context, actor)
      when kind in [:ui, :api, :mcp, :import, :repair] do
    cond do
      is_nil(actor) ->
        {:error, :provenance_actor_required}

      Actor.tenant_id(actor) != context.tenant_id ->
        {:error, :provenance_actor_tenant_mismatch}

      context.initiator_kind == :user and Actor.user_id(actor) != context.actor_id ->
        {:error, :provenance_actor_mismatch}

      context.initiator_kind == :api_client and actor.api_client_id != context.initiator_id ->
        {:error, :provenance_actor_mismatch}

      true ->
        :ok
    end
  end

  def validate_actor(%__MODULE__{} = context, %Actor{} = actor) do
    if Actor.tenant_id(actor) in [nil, context.tenant_id] do
      :ok
    else
      {:error, :provenance_actor_tenant_mismatch}
    end
  end

  def validate_actor(%__MODULE__{}, nil), do: :ok

  defp new!(attrs) do
    attrs =
      attrs
      |> Map.put_new(:schema_version, 1)
      |> Map.update(:executor_version, nil, &to_string/1)

    Enum.each(
      [:tenant_id, :executor_version, :executor_digest, :idempotency_scope, :idempotency_key],
      fn field ->
        if Map.get(attrs, field) in [nil, ""] do
          raise ArgumentError, "#{field} is required"
        end
      end
    )

    struct!(__MODULE__, attrs)
  end

  defp actor_identity!(actor) do
    tenant_id = Actor.tenant_id(actor) || raise ArgumentError, "actor tenant is required"
    user_id = Actor.user_id(actor)
    api_client_id = actor.api_client_id

    cond do
      user_id -> {tenant_id, :user, user_id, user_id}
      api_client_id -> {tenant_id, :api_client, api_client_id, nil}
      true -> raise ArgumentError, "authenticated actor identity is required"
    end
  end
end
