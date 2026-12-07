# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.RefundReceiptSourceLink do
  @moduledoc """
  Atomic causal graph projection for a UI RefundReceipt created from a SalesReceipt.

  The immutable root command authenticates the source-link evidence. The source
  SalesReceipt is locked before the root is written, and the reciprocal graph
  projection is upserted in the same transaction with pointers back to the root
  mutation and version.
  """

  import Ecto.Query

  alias Backfill.Domains.Document

  alias Backfill.Provenance.{
    Digest,
    MutationContext,
    ResourceAtomicCompanion
  }

  alias Backfill.Provenance.Specs.RefundReceipt, as: RefundReceiptSpec
  alias Backfill.Repo
  alias Backfill.Resources.Finance.{RefundReceipt, SalesReceipt}

  @behaviour ResourceAtomicCompanion

  @schema_version 1
  @source_document_type "sales_receipt"

  @enforce_keys [
    :tenant_id,
    :source_document_id,
    :source_evidence
  ]
  defstruct @enforce_keys

  @type t :: %__MODULE__{
          tenant_id: Ecto.UUID.t(),
          source_document_id: Ecto.UUID.t(),
          source_evidence: map()
        }

  @doc "Builds the server-owned source-link companion for one UI create command."
  @spec new(MutationContext.t(), map()) :: {:ok, t() | nil} | {:error, term()}
  def new(%MutationContext{} = context, payload) when is_map(payload) do
    case origin_reference(payload) do
      nil ->
        {:ok, nil}

      {@source_document_type, source_document_id}
      when context.group_kind == :ui and is_binary(source_document_id) ->
        state = %{
          "source_document_id" => source_document_id,
          "source_document_type" => @source_document_type,
          "target_locator" => RefundReceiptSpec.codec().target_locator!(payload),
          "tenant_id" => context.tenant_id
        }

        source_evidence = %{
          "digest" => Digest.component("refund-receipt-source-link-authority", state),
          "kind" => "refund_receipt_source_link_authority",
          "schema_version" => @schema_version,
          "state" => state
        }

        {:ok,
         %__MODULE__{
           tenant_id: context.tenant_id,
           source_document_id: source_document_id,
           source_evidence: source_evidence
         }}

      {_type, _id} ->
        {:error, :refund_receipt_source_link_not_supported}
    end
  rescue
    ArgumentError -> {:error, :refund_receipt_source_link_invalid}
  end

  def new(_context, _payload), do: {:error, :refund_receipt_source_link_invalid}

  @impl ResourceAtomicCompanion
  def source_evidence(%__MODULE__{source_evidence: source_evidence}), do: source_evidence

  @impl ResourceAtomicCompanion
  def group_kind(%__MODULE__{}), do: :ui

  @impl ResourceAtomicCompanion
  def prepare_atomic(
        %__MODULE__{} = companion,
        %MutationContext{} = context,
        %{
          input_payload: payload,
          opts: opts,
          spec: RefundReceiptSpec,
          target_locator: locator
        }
      ) do
    with :ok <- validate_context(companion, context, payload, locator, opts),
         {:ok, source} <- lock_source(companion) do
      {:ok,
       %{
         actor: Keyword.get(opts, :actor),
         source: source
       }}
    end
  end

  def prepare_atomic(_companion, _context, _claim),
    do: {:error, :refund_receipt_source_link_invalid}

  @impl ResourceAtomicCompanion
  def complete_atomic(
        %__MODULE__{} = companion,
        %{actor: actor, source: source},
        %{
          document: %RefundReceipt{} = receipt,
          mutation: mutation,
          version: version
        } = effect
      ) do
    attrs = %{
      tenant_id: companion.tenant_id,
      source_document_id: receipt.id,
      source_document_type: "refund_receipt",
      target_document_id: source.id,
      target_document_type: @source_document_type,
      edge_type: :refunds,
      source_system: receipt.source_system,
      source_ref: receipt.source_id,
      metadata: %{
        "root_mutation_id" => mutation.id,
        "root_version_id" => version.id,
        "source_link_digest" => companion.source_evidence["digest"]
      }
    }

    create_opts =
      [tenant: companion.tenant_id, return_notifications?: true]
      |> maybe_put(:actor, actor)

    case Document.create_document_edge(attrs, create_opts) do
      {:ok, edge, notifications} ->
        {:ok,
         effect
         |> Map.update(:notifications, notifications, &(&1 ++ notifications))
         |> Map.put(:source_link_edge, edge)}

      {:ok, edge} ->
        {:ok, Map.put(effect, :source_link_edge, edge)}

      {:error, reason} ->
        {:error, {:refund_receipt_source_link_failed, reason}}
    end
  end

  def complete_atomic(_companion, _state, _effect),
    do: {:error, :refund_receipt_source_link_invalid}

  # Five independent authority checks are intentionally kept together.
  # credo:disable-for-next-line Credo.Check.Refactor.CyclomaticComplexity
  defp validate_context(companion, context, payload, locator, opts) do
    expected =
      new(context, payload)
      |> case do
        {:ok, %__MODULE__{} = value} -> value
        _invalid -> nil
      end

    cond do
      companion.tenant_id != context.tenant_id ->
        {:error, :tenant_mismatch}

      context.group_kind != :ui ->
        {:error, :refund_receipt_source_link_group_kind_mismatch}

      Keyword.get(opts, :command_action) != :create ->
        {:error, :refund_receipt_source_link_create_required}

      not is_nil(Keyword.get(opts, :semantic_action)) ->
        {:error, :refund_receipt_source_link_semantic_action_invalid}

      is_nil(expected) or expected.source_evidence != companion.source_evidence ->
        {:error, :refund_receipt_source_link_evidence_mismatch}

      locator != companion.source_evidence["state"]["target_locator"] ->
        {:error, :refund_receipt_source_link_target_mismatch}

      true ->
        :ok
    end
  end

  defp lock_source(companion) do
    SalesReceipt
    |> where(
      [receipt],
      receipt.tenant_id == ^companion.tenant_id and
        receipt.id == ^companion.source_document_id and
        receipt.approval_status == :approved
    )
    |> lock("FOR SHARE")
    |> Repo.one()
    |> case do
      %SalesReceipt{} = source -> {:ok, source}
      nil -> {:error, :refund_receipt_source_sales_receipt_missing}
    end
  end

  defp origin_reference(payload) do
    metadata = Map.get(payload, "source_metadata") || %{}

    case {
      Map.get(metadata, "origin_document_type"),
      Map.get(metadata, "origin_document_id")
    } do
      {nil, nil} -> nil
      {type, id} -> {type, id}
    end
  end

  defp maybe_put(opts, _key, nil), do: opts
  defp maybe_put(opts, key, value), do: Keyword.put(opts, key, value)
end
