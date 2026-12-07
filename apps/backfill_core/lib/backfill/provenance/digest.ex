# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.Digest do
  @moduledoc """
  Versioned digest domains for immutable ledger mutation provenance.

  Digests are calculated from explicit allowlists. Persistence timestamps and
  mutable lifecycle status never silently enter a causal identity.
  """

  alias Backfill.LedgerCI.CanonicalJSON

  @group_codec_version 1
  @mutation_codec_version 2
  @set_codec_version 1
  @idempotency_codec_version 1
  @max_component_bytes 262_144
  @max_idempotency_key_bytes 4_096

  # Codec v1 permanently includes the retired environment/evidence slots. They
  # resolve to nil for standard-deployment contexts, preserving existing hashes
  # after the corresponding runtime fields and database columns are removed.
  @group_fields ~w(
    id tenant_id schema_version group_kind initiator_kind initiator_id actor_id
    executor_kind executor_id executor_version executor_digest connector_key
    connector_connection_id canonical_connection_id extension_id
    extension_version_id extension_digest import_job_id sync_run_id stream
    ingress_event_id provider provider_account_id provider_event_id
    provider_event_version idempotency_scope idempotency_key_hash correlation_id
    parent_group_id root_group_id ledger_environment_id ledger_evidence_id
    incident_id request_digest accepted_at
  )a

  @group_request_fields ~w(
    tenant_id schema_version group_kind initiator_kind initiator_id actor_id
    executor_kind executor_id executor_version executor_digest connector_key
    connector_connection_id canonical_connection_id extension_id
    extension_version_id extension_digest import_job_id sync_run_id stream
    ingress_event_id provider provider_account_id provider_event_id
    provider_event_version idempotency_scope idempotency_key_hash
    parent_group_id root_group_id ledger_environment_id ledger_evidence_id incident_id
  )a

  @mutation_fields ~w(
    id tenant_id schema_version mutation_group_id group_ordinal document_type
    document_id document_sequence target_locator target_locator_digest operation
    expected_base_version_id expected_base_content_hash result_version_id
    result_content_hash outcome reason_code causation_mutation_id root_mutation_id
    command_codec_version event_idempotency_scope event_idempotency_key_hash command
    command_digest read_set write_set read_set_digest write_set_digest replayability
    replayability_reason intent_digest accepted_at
  )a

  @mutation_intent_fields_v1 ~w(
    tenant_id schema_version mutation_group_id document_type
    document_id target_locator target_locator_digest operation
    expected_base_version_id expected_base_content_hash causation_mutation_id
    root_mutation_id command_codec_version event_idempotency_scope
    event_idempotency_key_hash command_digest read_set_digest write_set_digest
  )a

  @mutation_intent_fields_v2 ~w(
    tenant_id schema_version mutation_group_id group_ordinal document_type
    document_id target_locator target_locator_digest operation
    expected_base_version_id expected_base_content_hash causation_mutation_id
    root_mutation_id command_codec_version event_idempotency_scope
    event_idempotency_key_hash command_digest read_set_digest write_set_digest
  )a

  @doc "Returns the active group-origin digest codec version."
  @spec group_version() :: pos_integer()
  def group_version, do: @group_codec_version

  @doc "Returns the active mutation digest codec version."
  @spec mutation_version() :: pos_integer()
  def mutation_version, do: @mutation_codec_version

  @doc "Returns the active read/write-set digest codec version."
  @spec set_version() :: pos_integer()
  def set_version, do: @set_codec_version

  @doc "Returns the canonical byte limit for authenticated command and read/write-set components."
  @spec max_component_bytes() :: pos_integer()
  def max_component_bytes, do: @max_component_bytes

  @doc "Hashes the trusted initiating-operation envelope."
  @spec group_origin(map()) :: String.t()
  def group_origin(attrs) when is_map(attrs) do
    digest("ledger-mutation-group", @group_codec_version, take(attrs, @group_fields))
  end

  @doc "Hashes stable trusted group request identity for idempotency collision checks."
  @spec group_request(map()) :: String.t()
  def group_request(attrs) when is_map(attrs) do
    digest(
      "ledger-mutation-group-request",
      @group_codec_version,
      take(attrs, @group_request_fields)
    )
  end

  @doc "Normalizes an idempotency scope and hashes its untrusted raw key."
  @spec idempotency(String.t(), String.t()) :: {String.t(), String.t()}
  def idempotency(scope, key) when is_binary(scope) and is_binary(key) do
    normalized_scope = scope |> String.trim() |> String.downcase()
    normalized_key = String.trim(key)

    cond do
      normalized_scope == "" ->
        raise ArgumentError, "idempotency scope is required"

      byte_size(normalized_scope) > 255 ->
        raise ArgumentError, "idempotency scope exceeds 255 bytes"

      normalized_key == "" ->
        raise ArgumentError, "idempotency key is required"

      byte_size(normalized_key) > @max_idempotency_key_bytes ->
        raise ArgumentError,
              "idempotency key exceeds #{@max_idempotency_key_bytes} bytes"

      true ->
        key_hash =
          digest("ledger-mutation-idempotency-key", @idempotency_codec_version, normalized_key)

        {normalized_scope, key_hash}
    end
  end

  @doc "Hashes a canonical command or schema-aware read/write set."
  @spec component(String.t(), term()) :: String.t()
  @spec component(String.t(), term(), pos_integer()) :: String.t()
  @spec component(String.t(), term(), pos_integer(), pos_integer()) :: String.t()
  def component(kind, value, max_bytes \\ @max_component_bytes)
      when is_binary(kind) and is_integer(max_bytes) and max_bytes > 0 do
    component(kind, value, max_bytes, @set_codec_version)
  end

  def component(kind, value, max_bytes, 1)
      when is_binary(kind) and is_integer(max_bytes) and max_bytes > 0 do
    encoded = CanonicalJSON.encode!(value)

    if byte_size(encoded) > max_bytes do
      raise ArgumentError,
            "ledger mutation #{kind} exceeds #{max_bytes} canonical bytes"
    end

    digest("ledger-mutation-#{kind}", 1, value)
  end

  def component(kind, _value, max_bytes, version)
      when is_binary(kind) and is_integer(max_bytes) and max_bytes > 0 do
    raise ArgumentError, "unsupported component digest codec version: #{inspect(version)}"
  end

  @doc "Hashes the trusted mutation envelope, including component digests."
  @spec mutation(map()) :: String.t()
  @spec mutation(map(), pos_integer()) :: String.t()
  def mutation(attrs) when is_map(attrs) do
    mutation(attrs, @mutation_codec_version)
  end

  def mutation(attrs, version) when is_map(attrs) and version in [1, 2] do
    digest("canonical-mutation", version, take(attrs, @mutation_fields))
  end

  def mutation(attrs, version) when is_map(attrs) do
    raise ArgumentError, "unsupported mutation digest codec version: #{inspect(version)}"
  end

  @doc "Hashes stable mutation intent before outcome/result identity exists."
  @spec mutation_intent(map()) :: String.t()
  @spec mutation_intent(map(), pos_integer()) :: String.t()
  def mutation_intent(attrs) when is_map(attrs) do
    mutation_intent(attrs, @mutation_codec_version)
  end

  def mutation_intent(attrs, 1) when is_map(attrs) do
    digest("canonical-mutation-intent", 1, take(attrs, @mutation_intent_fields_v1))
  end

  def mutation_intent(attrs, 2) when is_map(attrs) do
    digest("canonical-mutation-intent", 2, take(attrs, @mutation_intent_fields_v2))
  end

  def mutation_intent(attrs, version) when is_map(attrs) do
    raise ArgumentError, "unsupported mutation intent digest codec version: #{inspect(version)}"
  end

  defp digest(domain, version, value) do
    CanonicalJSON.sha256(%{
      "domain" => domain,
      "version" => version,
      "value" => value
    })
  end

  defp take(attrs, fields) do
    Map.new(fields, fn field -> {field, fetch(attrs, field)} end)
  end

  defp fetch(attrs, field) do
    case Map.fetch(attrs, field) do
      {:ok, value} -> value
      :error -> Map.get(attrs, Atom.to_string(field))
    end
  end
end
