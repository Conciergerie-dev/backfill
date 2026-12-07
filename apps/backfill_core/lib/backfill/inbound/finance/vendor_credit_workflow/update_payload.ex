# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.Finance.VendorCreditWorkflow.UpdatePayload do
  @moduledoc false

  alias Backfill.Finance.CreditBalance
  alias Backfill.Inbound.Finance.VendorCreditAcceptedCommand
  alias Backfill.Provenance.Adapters.VendorCredit, as: VendorCreditAdapter
  alias Backfill.Provenance.Codecs.VendorCredit, as: VendorCreditCodec
  alias Backfill.Provenance.Digest
  alias Backfill.Provenance.ResourcePropagation
  alias Backfill.Provenance.Specs.VendorCredit, as: VendorCreditSpec
  alias Backfill.Provenance.StoredIntegrity
  alias Backfill.Repo
  alias Backfill.Resources.CanonicalMutation
  alias Backfill.Resources.Finance.VendorCredit
  alias Backfill.Resources.LedgerMutationGroup
  alias Backfill.TenantContext

  @document_type VendorCreditSpec.document_type()
  @legacy_document_type "vendor_credit"

  def accepted_update_payload(
        tenant,
        target_document_id,
        params,
        mutation_context,
        command_key
      ) do
    TenantContext.with(tenant.id, fn ->
      Repo.with_tenant(tenant.id, fn ->
        authenticate_update_payload(
          tenant.id,
          target_document_id,
          params,
          mutation_context,
          command_key
        )
      end)
    end)
  end

  defp authenticate_update_payload(
         tenant_id,
         target_document_id,
         params,
         mutation_context,
         command_key
       ) do
    case ResourcePropagation.accepted_actor_mutation(
           VendorCreditSpec,
           tenant_id,
           mutation_context,
           command_key
         ) do
      {%LedgerMutationGroup{} = group, %CanonicalMutation{} = mutation} ->
        accepted_mutation_payload(group, mutation, target_document_id, mutation_context)

      nil ->
        build_update_payload(tenant_id, target_document_id, params)
    end
  end

  defp accepted_mutation_payload(
         group,
         %CanonicalMutation{
           document_id: target_document_id,
           command: %{"input_payload" => payload}
         } = mutation,
         target_document_id,
         mutation_context
       ) do
    with :ok <- VendorCreditAcceptedCommand.validate_actor_group(group, mutation_context) do
      payload =
        payload
        |> Map.put("credit_id", Map.get(payload, "source_id"))
        |> Map.put("memo_id", Map.get(payload, "source_id"))
        |> Map.update("lines", [], &Enum.sort_by(&1, fn line -> line["line_number"] || 0 end))

      {:ok, payload,
       %{
         version_id: mutation.expected_base_version_id,
         content_hash: mutation.expected_base_content_hash,
         retry?: true
       }}
    end
  end

  defp accepted_mutation_payload(
         %LedgerMutationGroup{},
         %CanonicalMutation{},
         _target_document_id,
         _mutation_context
       ),
       do: {:error, :resource_update_target_mismatch}

  defp build_update_payload(tenant_id, target_document_id, params) do
    document = VendorCreditAdapter.get_document(tenant_id, target_document_id)

    with %VendorCredit{} = document <- document,
         {:ok, %{version: head}} <-
           StoredIntegrity.current_head(
             tenant_id,
             target_document_id,
             [@document_type, @legacy_document_type]
           ),
         locator when is_map(locator) <- vendor_credit_locator(head.payload),
         ^locator <- vendor_credit_locator(document) do
      payload =
        head.payload
        |> Map.merge(params)
        |> put_update_identity(document)
        |> CreditBalance.update_total(document)

      {:ok, payload, base_reference(head)}
    else
      nil -> {:error, :resource_update_target_missing}
      {:error, :stored_history_missing} -> {:error, :resource_head_missing}
      {:error, _integrity_reason} -> {:error, :resource_head_integrity_invalid}
      _locator_mismatch -> {:error, :resource_update_target_mismatch}
    end
  end

  def actor_command_target(:create, provenance) do
    if Keyword.has_key?(provenance, :target_document_id) do
      {:error, :vendor_credit_create_target_not_allowed}
    else
      {:ok, nil}
    end
  end

  def actor_command_target(:update, provenance) do
    case Keyword.fetch(provenance, :target_document_id) do
      {:ok, target_document_id} when is_binary(target_document_id) and target_document_id != "" ->
        {:ok, target_document_id}

      _missing_or_invalid ->
        {:error, :vendor_credit_update_target_required}
    end
  end

  def actor_command_target(_action, _provenance),
    do: {:error, :vendor_credit_action_identity_mismatch}

  def put_source_identity(params, surface, command_key) do
    {_scope, source_digest} =
      Digest.idempotency("vendor-credit-generated-source:#{surface}", command_key)

    params
    |> Map.put("memo_id", "#{surface}-#{source_digest}")
    |> Map.put("source_id", "#{surface}-#{source_digest}")
    |> Map.put("source_system", Atom.to_string(surface))
  end

  defp put_update_identity(payload, document) do
    payload
    |> Map.put("credit_id", document.source_id)
    |> Map.put("memo_id", document.source_id)
    |> Map.put("source_id", document.source_id)
    |> Map.put("source_system", document.source_system)
    |> Map.put("connection_id", document.connection_id)
  end

  def validate_api_vendor_reference(
        :api,
        %{"vendor_id" => vendor_id}
      )
      when vendor_id not in [nil, ""] do
    if Ecto.UUID.cast(vendor_id) == :error,
      do: {:error, :vendor_credit_vendor_id_invalid},
      else: :ok
  end

  def validate_api_vendor_reference(_surface, _payload), do: :ok

  def vendor_credit_locator(%VendorCredit{} = document) do
    %{
      "connection_id" => document.connection_id,
      "source_id" => document.source_id,
      "source_system" => document.source_system
    }
  end

  def vendor_credit_locator(payload) when is_map(payload) do
    payload
    |> VendorCreditCodec.normalize_payload()
    |> VendorCreditCodec.target_locator!()
  rescue
    ArgumentError -> :invalid
  end

  def base_reference(version) do
    %{
      version_id: version.id,
      content_hash: StoredIntegrity.content_hash(version),
      retry?: false
    }
  end
end
