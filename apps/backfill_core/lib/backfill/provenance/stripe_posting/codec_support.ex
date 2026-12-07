# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.StripePosting.CodecSupport do
  @moduledoc false

  alias Backfill.Provenance.{CanonicalContent, Digest, HookExecutionEvidence}

  @locator_fields ~w(connection_id source_id source_system)

  def version(_config, nil, %{
        "hook_execution" => %{"selection" => %{"action_type" => "create"}}
      }),
      do: 1

  def version(_config, nil, %{
        "hook_execution" => %{"selection" => %{"action_type" => "update"}}
      }),
      do: 2

  def version(config, _action, _dependencies) do
    raise ArgumentError, "#{config.resource} command requires authenticated dependencies"
  end

  def version(config, action, dependencies, nil), do: version(config, action, dependencies)

  def version(config, _action, _dependencies, _source_evidence) do
    raise ArgumentError, "#{config.resource} command source evidence is not supported"
  end

  def normalize_payload(config, payload) when is_map(payload) do
    payload
    |> normalize_value()
    |> normalize_identity_alias(config)
  end

  def target_locator!(config, payload) when is_map(payload) do
    normalized = normalize_payload(config, payload)
    source_system = normalized["source_system"]
    source_id = normalized["source_id"]
    connection_id = normalized["connection_id"]

    if source_system in [nil, ""] or source_id in [nil, ""] or
         Ecto.UUID.cast(connection_id) == :error do
      raise ArgumentError,
            "#{config.resource} command requires canonical connection_id, source_system, and source_id"
    end

    %{
      "connection_id" => connection_id,
      "source_id" => source_id,
      "source_system" => source_system
    }
  end

  def content_hash(_config, %{canonical_content_hash: hash}) when is_binary(hash), do: hash

  def content_hash(config, %{document_type: document_type, payload: payload}) do
    CanonicalContent.hash(document_type, normalize_payload(config, payload))
  end

  def build!(config, payload, base_payload, opts) when is_map(payload) do
    effective = normalize_payload(config, payload)
    input = normalize_payload(config, Keyword.get(opts, :input_payload, payload))
    dependencies = Keyword.get(opts, :runtime_dependencies)
    codec_version = version(config, Keyword.get(opts, :semantic_action), dependencies)

    command = %{
      "codec" => config.codec,
      "codec_version" => codec_version,
      "operation" => "replace",
      "base_replayability" => base_replayability(config, base_payload),
      "input_payload" => input,
      "payload" => effective,
      "hook_execution" => dependencies["hook_execution"],
      "connector_read" => dependencies["connector_read"],
      "dependency_digest" => dependencies["dependency_digest"]
    }

    case classify(config, command) do
      {:conflict_required, "stripe_posting_dependency_verification_required"} -> command
      {:conflict_required, reason} -> raise ArgumentError, reason
      {:unsupported, reason} -> raise ArgumentError, reason
      {:replayable, _state} -> command
    end
  end

  def retry_command!(config, codec_version, command, input_payload)
      when codec_version in [1, 2] and is_map(command) and is_map(input_payload) do
    candidate = Map.put(command, "input_payload", normalize_payload(config, input_payload))

    case classify(config, candidate) do
      {:conflict_required, "stripe_posting_dependency_verification_required"} -> candidate
      {:conflict_required, reason} -> raise ArgumentError, reason
      {:unsupported, reason} -> raise ArgumentError, reason
      {:replayable, _state} -> candidate
    end
  end

  def retry_command!(config, codec_version, _command, _input_payload) do
    raise ArgumentError, "#{config.codec} command codec version #{codec_version} is not retained"
  end

  def classify(config, %{
        "codec" => codec,
        "codec_version" => codec_version,
        "operation" => "replace",
        "base_replayability" => base_replayability,
        "input_payload" => input_payload,
        "payload" => payload,
        "hook_execution" => hook_execution,
        "connector_read" => connector_read,
        "dependency_digest" => dependency_digest
      })
      when codec == config.codec and codec_version in [1, 2] and is_map(input_payload) and
             is_map(payload) and is_map(hook_execution) and is_map(connector_read) and
             is_binary(dependency_digest) do
    dependencies = %{
      "connector_read" => connector_read,
      "hook_execution" => hook_execution
    }

    with :ok <- validate_payload(config, input_payload),
         :ok <- validate_payload(config, payload),
         :ok <- validate_base(base_replayability),
         true <- valid_hook_evidence?(config, codec_version, hook_execution),
         true <- valid_connector_read?(connector_read),
         true <- connector_read_matches_payload?(connector_read, input_payload),
         true <- connector_read_matches_payload?(connector_read, payload),
         true <-
           dependency_digest == Digest.component("stripe-posting-dependencies", dependencies) do
      {:conflict_required, "stripe_posting_dependency_verification_required"}
    else
      false -> {:unsupported, "#{config.resource}_dependency_evidence_invalid"}
      {:error, reason} -> {:conflict_required, reason}
    end
  end

  def classify(config, _command),
    do: {:unsupported, "#{config.resource}_command_schema_unsupported"}

  def read_set(_config, locator, head, command) do
    document_head =
      case head do
        nil ->
          nil

        version ->
          %{
            "content_hash" => content_hash(nil, version),
            "document_id" => version.document_id,
            "version_id" => version.id,
            "version_sequence" => version.version_sequence
          }
      end

    %{
      "connector_read" => command["connector_read"],
      "dependency_digest" => command["dependency_digest"],
      "document_head" => document_head,
      "hook_execution" => command["hook_execution"],
      "target_locator" => locator
    }
  end

  def write_set(config, %{"payload" => payload}, base_payload) do
    current = normalize_payload(config, payload)
    base = normalize_payload(config, base_payload || %{})

    %{
      "changed_fields" =>
        current
        |> Map.keys()
        |> Kernel.++(Map.keys(base))
        |> Enum.uniq()
        |> Enum.reject(&(&1 in @locator_fields))
        |> Enum.filter(&(Map.get(current, &1) != Map.get(base, &1)))
        |> Enum.sort(),
      "from_content_hash" => CanonicalContent.hash(config.codec, base),
      "to_content_hash" => CanonicalContent.hash(config.codec, current)
    }
  end

  defp validate_payload(config, payload) do
    locator = target_locator!(config, payload)
    identity = Map.get(payload, config.identity_field)

    cond do
      identity in [nil, ""] ->
        {:error, "#{config.resource}_source_identity_required"}

      identity != locator["source_id"] ->
        {:error, "#{config.resource}_source_identity_mismatch"}

      Map.get(payload, "currency") in [nil, ""] ->
        {:error, "#{config.resource}_currency_required"}

      Map.get(payload, "amount") in [nil, ""] ->
        {:error, "#{config.resource}_amount_required"}

      true ->
        :ok
    end
  end

  defp validate_base("none"), do: :ok
  defp validate_base("replayable"), do: :ok
  defp validate_base(_other), do: {:error, "stripe_posting_base_schema_unsupported"}

  defp base_replayability(_config, nil), do: "none"

  defp base_replayability(config, payload) when is_map(payload) do
    case validate_payload(config, normalize_payload(config, payload)) do
      :ok -> "replayable"
      _error -> "unsupported"
    end
  rescue
    ArgumentError -> "unsupported"
  end

  defp valid_hook_evidence?(config, codec_version, evidence) do
    action_type = if codec_version == 1, do: "create", else: "update"

    HookExecutionEvidence.valid_evidence?(evidence) and
      get_in(evidence, ["selection", "action_type"]) == action_type and
      get_in(evidence, ["selection", "entity_type"]) == config.entity_type and
      get_in(evidence, ["selection", "execution_surface"]) == "not_hook_capable"
  end

  defp valid_connector_read?(
         %{
           "authority" => authority,
           "canonical_connection_id" => canonical_connection_id,
           "connector_connection_id" => connector_connection_id,
           "connector_extension_id" => connector_extension_id,
           "extension_id" => extension_id,
           "extension_version_id" => extension_version_id,
           "extension_digest" => extension_digest,
           "provider" => provider,
           "tenant_id" => tenant_id,
           "schema_version" => 1
         } = read
       )
       when authority in ["import_run", "signed_webhook"] and is_binary(extension_digest) and
              is_binary(provider) do
    Enum.all?(
      [
        canonical_connection_id,
        connector_connection_id,
        connector_extension_id,
        extension_id,
        extension_version_id,
        tenant_id
      ],
      &(Ecto.UUID.cast(&1) != :error)
    ) and valid_authority_identity?(read)
  end

  defp valid_connector_read?(_read), do: false

  defp valid_authority_identity?(%{
         "authority" => "import_run",
         "import_job_id" => import_job_id,
         "stream" => stream,
         "accepted_at" => accepted_at,
         "ingress_event_id" => nil,
         "execution" => %{
           "import_job_id" => import_job_id,
           "stream" => stream,
           "sync_run_id" => sync_run_id,
           "schema_version" => 1
         }
       }),
       do:
         Ecto.UUID.cast(import_job_id) != :error and Ecto.UUID.cast(sync_run_id) != :error and
           is_binary(stream) and is_binary(accepted_at)

  defp valid_authority_identity?(%{
         "authority" => "signed_webhook",
         "import_job_id" => nil,
         "ingress_event_id" => ingress_event_id,
         "provider_event_id" => provider_event_id,
         "accepted_at" => accepted_at,
         "execution" => %{
           "auth_mode" => "stripe_signature",
           "provider_event_id" => provider_event_id,
           "provider_event_type" => provider_event_type,
           "raw_body_sha256" => raw_body_sha256,
           "raw_payload_id" => raw_payload_id,
           "signature_timestamp" => signature_timestamp,
           "schema_version" => 1
         }
       }),
       do:
         Ecto.UUID.cast(ingress_event_id) != :error and is_binary(provider_event_id) and
           is_binary(provider_event_type) and is_binary(accepted_at) and
           Ecto.UUID.cast(raw_payload_id) != :error and is_integer(signature_timestamp) and
           Regex.match?(~r/\A[0-9a-f]{64}\z/, raw_body_sha256)

  defp valid_authority_identity?(_read), do: false

  defp connector_read_matches_payload?(read, payload) do
    read["canonical_connection_id"] == payload["connection_id"] and
      read["provider"] == payload["source_system"]
  end

  defp normalize_identity_alias(payload, config) do
    source_id = payload["source_id"] || payload[config.identity_field] || payload["id"]

    payload
    |> Map.put("source_id", source_id)
    |> Map.put(config.identity_field, source_id)
  end

  defp normalize_value(%Decimal{} = value),
    do: value |> Decimal.normalize() |> Decimal.to_string(:normal)

  defp normalize_value(%DateTime{} = value), do: DateTime.to_iso8601(value)
  defp normalize_value(%NaiveDateTime{} = value), do: NaiveDateTime.to_iso8601(value)
  defp normalize_value(%Date{} = value), do: Date.to_iso8601(value)

  defp normalize_value(value) when is_map(value) do
    Map.new(value, fn {key, nested} -> {to_string(key), normalize_value(nested)} end)
  end

  defp normalize_value(value) when is_list(value), do: Enum.map(value, &normalize_value/1)

  defp normalize_value(value) when is_atom(value) and not is_boolean(value),
    do: Atom.to_string(value)

  defp normalize_value(value), do: value
end
