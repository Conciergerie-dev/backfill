# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.Specs.Expense do
  @moduledoc "Registered shared-writer binding for canonical Expenses."

  alias Backfill.Inbound.Finance.ExpenseReactor
  alias Backfill.Provenance.Adapters.Expense, as: ExpenseAdapter
  alias Backfill.Provenance.Codecs.Expense, as: ExpenseCodec
  alias Backfill.Provenance.{ResourceWriter, ResourceWriterStep}
  alias Backfill.Resources.Finance.Expense

  @behaviour Backfill.Provenance.ResourceSpec

  @impl true
  def resource_id, do: :expense

  @impl true
  def resource, do: Expense

  @impl true
  def reactor, do: ExpenseReactor

  @impl true
  def reactor_entrypoint,
    do: %{
      step: :persist,
      module: ResourceWriterStep,
      function: :dispatch,
      arguments: %{
        tenant: {:input, :tenant},
        canonical: {:result, :build_canonical},
        payload_map: {:result, :validate_canonical}
      }
    }

  @impl true
  def document_type, do: "finance.expense"

  @impl true
  def event_scope, do: "expense"

  @impl true
  def actor_actions,
    do: [:create, :update, :submit, :approve, :reject, :void, :delete, :categorize, :post]

  @impl true
  def codec, do: ExpenseCodec

  @impl true
  def adapter, do: ExpenseAdapter

  @impl true
  def writer, do: ResourceWriter
end
