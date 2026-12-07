# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Testing.Provenance.ContractAdapter do
  @moduledoc false

  alias Backfill.Documents.Versioning
  alias Backfill.Provenance.Adapters.Expense, as: ExpenseAdapter

  @behaviour Backfill.Provenance.ResourceAdapter

  @document_type "test.provenance_resource"

  @impl true
  def resource, do: Backfill.Resources.Finance.Expense

  @impl true
  def document_type, do: @document_type

  @impl true
  defdelegate normalize_canonical(canonical), to: ExpenseAdapter

  @impl true
  defdelegate locate_document(tenant_id, locator), to: ExpenseAdapter

  @impl true
  def get_document(tenant_id, document_id) do
    if Process.get({__MODULE__, :hide_documents?}, false) do
      nil
    else
      ExpenseAdapter.get_document(tenant_id, document_id)
    end
  end

  @impl true
  def prepare_dependencies(_tenant, _opts) do
    Process.get({__MODULE__, :prepare_dependencies_result}, {:ok, nil})
  end

  @impl true
  def effective_dependencies(_document, nil), do: {:ok, nil}

  @impl true
  def rejected_dependencies(nil, _reason), do: nil

  @impl true
  def create_document(tenant, canonical, payload, opts) do
    if Keyword.get(opts, :conformance_fault) == :document do
      {:error, :injected_document_fault}
    else
      ExpenseAdapter.create_document(tenant, canonical, payload, opts)
    end
  end

  @impl true
  defdelegate update_document(tenant, document, canonical, payload, opts), to: ExpenseAdapter

  @impl true
  defdelegate semantic_action(tenant, document, action, canonical, payload, opts),
    to: ExpenseAdapter

  @impl true
  defdelegate effective_payload(input, document), to: ExpenseAdapter

  @impl true
  def persist_version(%{opts: opts} = params) do
    if Keyword.get(opts, :conformance_fault) == :version do
      {:error, :injected_version_fault}
    else
      persist_version_result(params)
    end
  end

  defp persist_version_result(%{
         tenant: tenant,
         document: document,
         parent: parent,
         payload: payload,
         content_hash: content_hash,
         content_hash_version: content_hash_version,
         mutation_id: mutation_id,
         version_id: version_id,
         semantic_action: semantic_action,
         opts: opts
       }) do
    canonical = %{
      amount: document.amount,
      currency: document.currency,
      document_date: document.document_date,
      effective_date: document.effective_date,
      occurred_at: document.expense_date,
      status: document.approval_status,
      total_amount: document.total_amount
    }

    version_opts = [
      canonical: canonical,
      canonical_content_hash: content_hash,
      canonical_content_hash_version: content_hash_version,
      mutation_id: mutation_id,
      parent_version_id: parent && parent.id,
      payload_map: payload,
      version_id: version_id
    ]

    version_opts =
      if semantic_action in [:void, :delete],
        do: Keyword.put(version_opts, :version_type, :tombstone),
        else: version_opts

    version_opts =
      if Keyword.get(opts, :version_fault) == :persisted_content_hash,
        do: Keyword.put(version_opts, :canonical_content_hash, String.duplicate("f", 64)),
        else: version_opts

    version_opts =
      case Keyword.get(opts, :actor) do
        nil -> version_opts
        actor -> Keyword.put(version_opts, :actor, actor)
      end

    with {:ok, version} <-
           Versioning.create_version(document, @document_type, tenant.id, version_opts) do
      case Keyword.get(opts, :version_fault) do
        :returned_document_type ->
          {:ok, %{version | document_type: "wrong.returned.type"}}

        :persisted_content_hash ->
          {:ok, version}

        nil ->
          {:ok, version}
      end
    end
  end

  @impl true
  def persist_lines(_tenant, _document, _version, _canonical, opts) do
    if Keyword.get(opts, :conformance_fault) == :lines,
      do: {:error, :injected_lines_fault},
      else: {:ok, []}
  end

  @impl true
  def operation(_command, nil), do: :create
  def operation(_command, _base), do: :patch

  @impl true
  def enqueue_policies(version, tenant_id, opts) do
    if Keyword.get(opts, :conformance_fault) == :policy do
      {:error, :injected_policy_fault}
    else
      Versioning.enqueue_policies(version, tenant_id, opts)
    end
  end
end
