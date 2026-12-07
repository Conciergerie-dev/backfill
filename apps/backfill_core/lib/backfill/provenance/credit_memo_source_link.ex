# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.CreditMemoSourceLink do
  @moduledoc """
  Atomic causal graph projection for a CreditMemo created from an Invoice.

  The server-owned evidence binds the invoice and CreditMemo locator into the
  immutable root command. The invoice is locked before the root write and the
  `:refunds` edge is committed in the same transaction as the canonical
  version, mutation, policy enqueue, and audit effect.
  """

  import Ecto.Query

  alias Backfill.Domains.Document

  alias Backfill.Provenance.{
    Digest,
    MutationContext,
    ResourceAtomicCompanion
  }

  alias Backfill.Provenance.Specs.CreditMemo, as: CreditMemoSpec
  alias Backfill.Repo
  alias Backfill.Resources.Finance.{CreditMemo, Invoice}

  @behaviour ResourceAtomicCompanion

  @schema_version 1
  @allowed_group_kinds [:ui, :api, :mcp]

  @enforce_keys [:tenant_id, :invoice_id, :group_kind, :source_evidence]
  defstruct @enforce_keys

  @type t :: %__MODULE__{
          tenant_id: Ecto.UUID.t(),
          invoice_id: Ecto.UUID.t(),
          group_kind: :ui | :api | :mcp,
          source_evidence: map()
        }

  @doc "Builds the server-owned Invoice relationship for an ordinary create command."
  @spec new(MutationContext.t(), map()) :: {:ok, t() | nil} | {:error, term()}
  def new(%MutationContext{} = context, payload) when is_map(payload) do
    case Map.get(payload, "invoice_id") do
      invoice_id when invoice_id in [nil, ""] ->
        {:ok, nil}

      invoice_id
      when is_binary(invoice_id) and context.group_kind in @allowed_group_kinds ->
        case Ecto.UUID.cast(invoice_id) do
          {:ok, invoice_id} ->
            state = %{
              "group_kind" => Atom.to_string(context.group_kind),
              "invoice_id" => invoice_id,
              "target_locator" => CreditMemoSpec.codec().target_locator!(payload),
              "tenant_id" => context.tenant_id
            }

            source_evidence = %{
              "digest" => Digest.component("credit-memo-source-link-authority", state),
              "kind" => "credit_memo_source_link_authority",
              "schema_version" => @schema_version,
              "state" => state
            }

            {:ok,
             %__MODULE__{
               tenant_id: context.tenant_id,
               invoice_id: invoice_id,
               group_kind: context.group_kind,
               source_evidence: source_evidence
             }}

          :error ->
            {:error, :credit_memo_source_invoice_invalid}
        end

      _invalid ->
        {:error, :credit_memo_source_link_not_supported}
    end
  rescue
    ArgumentError -> {:error, :credit_memo_source_link_invalid}
  end

  def new(_context, _payload), do: {:error, :credit_memo_source_link_invalid}

  @impl ResourceAtomicCompanion
  def source_evidence(%__MODULE__{source_evidence: source_evidence}), do: source_evidence

  @impl ResourceAtomicCompanion
  def group_kind(%__MODULE__{group_kind: group_kind}), do: group_kind

  @impl ResourceAtomicCompanion
  def prepare_atomic(
        %__MODULE__{} = companion,
        %MutationContext{} = context,
        %{
          input_payload: payload,
          opts: opts,
          spec: CreditMemoSpec,
          target_locator: locator
        }
      ) do
    with :ok <- validate_context(companion, context, payload, locator, opts),
         {:ok, invoice} <- lock_invoice(companion) do
      {:ok, %{actor: Keyword.get(opts, :actor), invoice: invoice}}
    end
  end

  def prepare_atomic(_companion, _context, _claim),
    do: {:error, :credit_memo_source_link_invalid}

  @impl ResourceAtomicCompanion
  def complete_atomic(
        %__MODULE__{} = companion,
        %{actor: actor, invoice: invoice},
        %{
          document: %CreditMemo{} = credit_memo,
          mutation: mutation,
          version: version
        } = effect
      ) do
    attrs = %{
      tenant_id: companion.tenant_id,
      source_document_id: credit_memo.id,
      source_document_type: "credit_memo",
      target_document_id: invoice.id,
      target_document_type: "invoice",
      edge_type: :refunds,
      source_system: credit_memo.source_system,
      source_ref: credit_memo.source_id,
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
        {:error, {:credit_memo_source_link_failed, reason}}
    end
  end

  def complete_atomic(_companion, _state, _effect),
    do: {:error, :credit_memo_source_link_invalid}

  defp validate_context(companion, context, payload, locator, opts) do
    expected =
      case new(context, payload) do
        {:ok, %__MODULE__{} = value} -> value
        _invalid -> nil
      end

    checks = [
      {companion.tenant_id == context.tenant_id, :tenant_mismatch},
      {companion.group_kind == context.group_kind, :credit_memo_source_link_group_kind_mismatch},
      {Keyword.get(opts, :command_action) == :create, :credit_memo_source_link_create_required},
      {is_nil(Keyword.get(opts, :semantic_action)),
       :credit_memo_source_link_semantic_action_invalid},
      {not is_nil(expected) and expected.source_evidence == companion.source_evidence,
       :credit_memo_source_link_evidence_mismatch},
      {locator == companion.source_evidence["state"]["target_locator"],
       :credit_memo_source_link_target_mismatch}
    ]

    case Enum.find(checks, fn {valid?, _reason} -> not valid? end) do
      nil -> :ok
      {_invalid, reason} -> {:error, reason}
    end
  end

  defp lock_invoice(companion) do
    Invoice
    |> where(
      [invoice],
      invoice.tenant_id == ^companion.tenant_id and invoice.id == ^companion.invoice_id
    )
    |> lock("FOR SHARE")
    |> Repo.one()
    |> case do
      %Invoice{} = invoice -> {:ok, invoice}
      nil -> {:error, :credit_memo_source_invoice_missing}
    end
  end

  defp maybe_put(opts, _key, nil), do: opts
  defp maybe_put(opts, key, value), do: Keyword.put(opts, key, value)
end
