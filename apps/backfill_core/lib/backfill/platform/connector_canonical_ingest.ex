# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Platform.ConnectorCanonicalIngest do
  @moduledoc "Host-owned bank imports with source identity, currency checks and provenance."

  alias Backfill.Domains.Banking
  alias Backfill.Money.OperationalEvents
  alias Backfill.Platform.ConnectorCurrencyCapabilities
  alias Backfill.Resources.Tenant

  @banking_routes %{
    bank_account: %{
      kind: :banking,
      document_type: "bank_account",
      identity_field: "bank_account_id",
      action: :ingest_bank_account
    },
    bank_transaction: %{
      kind: :banking,
      document_type: "bank_transaction",
      identity_field: "transaction_id",
      action: :ingest_bank_transaction
    }
  }

  @route_aliases %{
    "bank_account" => :bank_account,
    "bank_transaction" => :bank_transaction
  }

  def ingest_native_bank(connection, descriptor, identity, stream, document_type, payload, job_id) do
    with true <- document_type in descriptor.canonical_types,
         {:ok, route} <- banking_route_for(document_type),
         {:ok, tenant} <- load_tenant(connection.tenant_id) do
      context = %{
        tenant_id: connection.tenant_id,
        connector_key: connection.connector,
        connection_id: connection.connection_id,
        canonical_connection_id: connection.id,
        connector_version: descriptor.version,
        connector_manifest: %{"currencyCapabilities" => descriptor.currency_capabilities},
        provider: descriptor.provider,
        provider_account_id: connection.account_id,
        stream: stream,
        source: "native_connector",
        native_import_job_id: job_id,
        native_implementation: identity
      }

      ingest_payload(route, tenant, context, payload, [])
    else
      false -> {:error, :unsupported_native_canonical_type}
      {:error, _reason} = error -> error
    end
  end

  defp banking_route_for(document_type) do
    key = normalized_route_key(document_type)

    case Map.get(@route_aliases, key) do
      route_key when route_key in [:bank_account, :bank_transaction] ->
        {:ok, Map.fetch!(@banking_routes, route_key)}

      _route_key ->
        {:error, :unsupported}
    end
  end

  defp normalized_route_key(document_type) do
    document_type
    |> String.trim()
    |> String.replace_prefix("finance.", "")
    |> String.replace_prefix("Finance.", "")
    |> String.replace("-", "_")
    |> String.downcase()
  end

  defp validate_payload(payload) when is_map(payload), do: {:ok, stringify_keys(payload)}

  defp validate_payload(_payload),
    do: {:error, "ingest.canonical payload must be an object."}

  defp load_tenant(tenant_id) do
    case Ash.get(Tenant, tenant_id, authorize?: false, not_found_error?: false) do
      {:ok, nil} -> {:error, "Tenant not found for ingest.canonical."}
      {:ok, tenant} -> {:ok, tenant}
      {:error, error} -> {:error, "Failed to load tenant for ingest.canonical: #{inspect(error)}"}
    end
  end

  defp envelope_payload(route, payload, context) do
    payload
    |> Map.put("source_system", context.provider)
    |> Map.put("connection_id", context.canonical_connection_id)
    |> normalize_identity(route)
    |> put_provenance(route, context)
  end

  defp normalize_identity(payload, %{identity_field: identity_field}) do
    source_id = first_present([payload["source_id"], payload[identity_field], payload["id"]])

    if present?(source_id) do
      payload
      |> put_absent(identity_field, source_id)
      |> put_absent("source_id", source_id)
    else
      payload
    end
  end

  defp put_provenance(payload, route, context) do
    provenance =
      %{
        "source" => context.source,
        "nativeImplementation" => context.native_implementation,
        "nativeImportJobId" => context.native_import_job_id,
        "canonicalIngestKey" => canonical_ingest_key(route, payload, context),
        "connectorKey" => context.connector_key,
        "canonicalConnectionId" => context.canonical_connection_id,
        "connectionId" => context.connection_id,
        "connectorVersion" => context.connector_version,
        "provider" => context.provider,
        "providerAccountId" => context.provider_account_id,
        "stream" => context.stream
      }
      |> reject_nil_values()

    metadata =
      case payload["metadata"] do
        %{} = metadata -> metadata
        _metadata -> %{}
      end

    backfill = Map.get(metadata, "backfill", %{})

    Map.put(
      payload,
      "metadata",
      Map.put(metadata, "backfill", Map.put(backfill, "provenance", provenance))
    )
  end

  defp ingest_payload(%{kind: :banking} = route, tenant, context, payload, _opts) do
    with {:ok, payload} <- validate_payload(payload),
         :ok <- validate_currency_payload(context, payload, tenant),
         payload <- envelope_payload(route, payload, context),
         {:ok, result} <- ingest_banking_payload(route, tenant, payload) do
      {:ok, response(route, result, context)}
    end
  end

  defp validate_currency_payload(context, payload, tenant) do
    case ConnectorCurrencyCapabilities.validate_payload(
           context.connector_manifest,
           payload,
           tenant
         ) do
      :ok ->
        :ok

      {:error, reason} = error ->
        OperationalEvents.record(tenant.id, :connector_rejection,
          currency:
            payload["currency"] || payload["currency_code"] ||
              payload["transaction_currency"],
          reason: reason,
          source: "connector_ingest",
          metadata: %{
            "connectorKey" => context.connector_key,
            "provider" => context.provider,
            "connectionId" => context.connection_id
          }
        )

        error
    end
  end

  defp ingest_banking_payload(%{action: :ingest_bank_account}, tenant, payload) do
    case Banking.ingest_bank_account(
           %{tenant_id: tenant.id, canonical: payload},
           tenant: tenant.id,
           authorize?: false
         ) do
      {:ok, bank_account} ->
        {:ok, banking_result(bank_account)}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp ingest_banking_payload(%{action: :ingest_bank_transaction}, tenant, payload) do
    case normalize_optional_string(payload["bank_account_id"]) do
      nil ->
        {:error, "bank_transaction ingest requires bank_account_id."}

      bank_account_id ->
        case Banking.ingest_bank_transaction(
               %{
                 "tenant_id" => tenant.id,
                 "bank_account_id" => bank_account_id,
                 "canonical" => payload
               },
               tenant: tenant.id,
               authorize?: false
             ) do
          {:ok, bank_transaction} ->
            {:ok, banking_result(bank_transaction)}

          {:error, reason} ->
            {:error, reason}
        end
    end
  end

  defp banking_result(resource) do
    %{
      document_id: resource.id,
      document_version_id: nil,
      payload_hash: nil
    }
  end

  defp response(route, result, context) do
    %{
      "status" => "ingested",
      "documentType" => route.document_type,
      "documentId" => Map.get(result, :document_id),
      "documentVersionId" => Map.get(result, :document_version_id),
      "payloadHash" => Map.get(result, :payload_hash),
      "provenance" =>
        %{
          "source" => context.source,
          "connectorKey" => context.connector_key,
          "canonicalConnectionId" => context.canonical_connection_id,
          "connectionId" => context.connection_id,
          "provider" => context.provider,
          "stream" => context.stream,
          "mutationGroupId" => Map.get(result, :mutation_group_id),
          "mutationId" => Map.get(result, :mutation_id),
          "mutationOutcome" => Map.get(result, :mutation_outcome)
        }
        |> reject_nil_values()
    }
  end

  defp normalize_optional_string(nil), do: nil

  defp normalize_optional_string(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp normalize_optional_string(_value), do: nil

  defp stringify_keys(map) do
    Map.new(map, fn
      {key, value} when is_atom(key) -> {Atom.to_string(key), value}
      {key, value} -> {to_string(key), value}
    end)
  end

  defp first_present(values), do: Enum.find_value(values, &identity_value/1)

  defp identity_value(value) when is_binary(value), do: normalize_optional_string(value)

  defp identity_value(value) when is_integer(value), do: Integer.to_string(value)

  defp identity_value(value) when is_float(value), do: Float.to_string(value)

  defp identity_value(_value), do: nil

  defp put_absent(payload, key, value) do
    if identity_value(payload[key]), do: payload, else: Map.put(payload, key, value)
  end

  defp canonical_ingest_key(route, payload, context) do
    source_id = payload["source_id"]

    if present?(source_id) do
      [
        context.tenant_id,
        context.canonical_connection_id,
        payload["source_system"],
        route.document_type,
        source_id
      ]
      |> Enum.join(":")
    end
  end

  defp present?(value) when is_binary(value), do: String.trim(value) != ""

  defp present?(value), do: not is_nil(value)

  defp reject_nil_values(map) do
    map
    |> Enum.reject(fn {_key, value} -> is_nil(value) end)
    |> Map.new()
  end
end
