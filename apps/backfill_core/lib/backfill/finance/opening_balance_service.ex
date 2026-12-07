# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Finance.OpeningBalanceService do
  @moduledoc """
  Executes one authenticated opening-balance system command.

  Customer and vendor creation identities are authoritative source commands.
  Positive and negative balances select exactly one registered resource writer:

  - Customer positive → Invoice
  - Customer negative → CreditMemo
  - Vendor positive → VendorBill
  - Vendor negative → VendorCredit

  Each enabled command binds the tenant, entity UUID, persisted source command,
  as-of date, currency, positive amount, opening-balance-equity account UUID,
  stable line identity, and deterministic target occurrence. Canonical resource,
  version, mutation, policy enqueue, and group finalization commit atomically.
  """

  require Logger

  alias Backfill.Domains.Platform

  alias Backfill.Inbound.Finance.{
    CreditMemoWorkflow,
    InvoiceWorkflow,
    VendorBillWorkflow,
    VendorCreditWorkflow
  }

  alias Backfill.Provenance.{GlMutationRegistry, OpeningBalanceOccurrence}
  alias Backfill.Repo

  @allowed_opts [:policy_enqueue_fun]

  @doc """
  Creates one customer opening-balance occurrence.

  Zero, nil, blank, and unparsable amounts remain no-ops. Positive amounts route
  to Invoice; negative amounts route to CreditMemo with their absolute value.
  """
  def create_customer_opening_balance(
        tenant_id,
        customer_id,
        amount,
        as_of_date,
        currency,
        opts \\ []
      ) do
    with :ok <- validate_opts(opts),
         {:ok, decimal} <- parse_amount(amount) do
      case Decimal.compare(decimal, 0) do
        :gt ->
          execute(
            %{
              amount: decimal,
              as_of_date: as_of_date,
              currency: currency,
              entity_id: customer_id,
              entity_type: :customer,
              expected_source_id: nil,
              resource: :invoice,
              tenant_id: tenant_id
            },
            opts
          )

        :lt ->
          execute(
            %{
              amount: Decimal.abs(decimal),
              as_of_date: as_of_date,
              currency: currency,
              entity_id: customer_id,
              entity_type: :customer,
              expected_source_id: nil,
              resource: :credit_memo,
              tenant_id: tenant_id
            },
            opts
          )

        :eq ->
          :skip
      end
    else
      :skip -> :skip
      {:error, _reason} = error -> error
    end
  end

  @doc """
  Creates one vendor opening-balance occurrence.

  Positive amounts route to VendorBill; negative amounts route to VendorCredit
  with their absolute value.
  """
  def create_vendor_opening_balance(
        tenant_id,
        vendor_id,
        vendor_source_id,
        amount,
        as_of_date,
        currency,
        opts \\ []
      ) do
    with :ok <- validate_opts(opts),
         {:ok, decimal} <- parse_amount(amount) do
      case Decimal.compare(decimal, 0) do
        :gt ->
          execute(
            %{
              amount: decimal,
              as_of_date: as_of_date,
              currency: currency,
              entity_id: vendor_id,
              entity_type: :vendor,
              expected_source_id: vendor_source_id,
              resource: :vendor_bill,
              tenant_id: tenant_id
            },
            opts
          )

        :lt ->
          execute(
            %{
              amount: Decimal.abs(decimal),
              as_of_date: as_of_date,
              currency: currency,
              entity_id: vendor_id,
              entity_type: :vendor,
              expected_source_id: vendor_source_id,
              resource: :vendor_credit,
              tenant_id: tenant_id
            },
            opts
          )

        :eq ->
          :skip
      end
    else
      :skip -> :skip
      {:error, _reason} = error -> error
    end
  end

  defp execute(command, opts) do
    tenant_id = command.tenant_id

    with {:ok, tenant} <- Platform.get_tenant(tenant_id, tenant: tenant_id, authorize?: false),
         {:ok, prepared} <-
           OpeningBalanceOccurrence.prepare(
             command.tenant_id,
             command.entity_type,
             command.entity_id,
             command.resource,
             command.amount,
             command.as_of_date,
             command.currency
           ),
         :ok <- validate_source_id(prepared.source_evidence, command.expected_source_id),
         {:ok, result} <-
           workflow(command.resource).process(
             tenant,
             prepared.payload,
             [
               atomic_companion: prepared.atomic_companion,
               command_action: :create,
               default_connection?: false,
               finalize_mutation_group?: true,
               mutation_context: prepared.mutation_context,
               mutation_event: prepared.mutation_event,
               quarantine?: false,
               reactor_async?: false,
               source_evidence: prepared.source_evidence,
               workflow_tracking?: false
             ] ++ opts
           ),
         {:ok, spec} <- GlMutationRegistry.fetch_provenance_spec(command.resource),
         document when not is_nil(document) <-
           Repo.with_tenant(tenant_id, fn ->
             spec.adapter().get_document(tenant_id, result.document_id)
           end) do
      {:ok, document}
    else
      nil ->
        {:error, :opening_balance_result_document_missing}

      {:error, reason} = error ->
        Logger.warning(
          "Opening balance #{command.resource} command failed for #{command.entity_type} #{command.entity_id}: #{inspect(reason)}"
        )

        case {command.resource, reason} do
          {:vendor_bill, :provenance_resource_not_registered} ->
            {:error, :vendor_bill_opening_balance_registry_dependency_blocked}

          {:vendor_credit, :provenance_resource_not_registered} ->
            {:error, :vendor_credit_opening_balance_registry_dependency_blocked}

          _other ->
            error
        end
    end
  end

  defp workflow(:invoice), do: InvoiceWorkflow
  defp workflow(:credit_memo), do: CreditMemoWorkflow
  defp workflow(:vendor_bill), do: VendorBillWorkflow
  defp workflow(:vendor_credit), do: VendorCreditWorkflow

  defp validate_source_id(_source_evidence, nil), do: :ok

  defp validate_source_id(source_evidence, expected_source_id)
       when is_binary(expected_source_id) do
    if get_in(source_evidence, ["state", "entity", "source_id"]) == expected_source_id,
      do: :ok,
      else: {:error, :opening_balance_source_command_mismatch}
  end

  defp validate_source_id(_source_evidence, _expected_source_id),
    do: {:error, :opening_balance_source_command_mismatch}

  defp validate_opts(opts) when is_list(opts) do
    case Keyword.keys(opts) -- @allowed_opts do
      [] -> :ok
      [_unsupported | _] -> {:error, :opening_balance_options_invalid}
    end
  end

  defp validate_opts(_opts), do: {:error, :opening_balance_options_invalid}

  defp parse_amount(nil), do: :skip
  defp parse_amount(""), do: :skip

  defp parse_amount(amount) do
    case Decimal.cast(amount) do
      {:ok, decimal} -> {:ok, decimal}
      :error -> :skip
    end
  end
end
