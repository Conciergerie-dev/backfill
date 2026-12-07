# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.Specs.ManualJournalEntry do
  @moduledoc "Shared-writer binding for authenticated manual JournalEntry commands."

  alias Backfill.Inbound.Finance.ManualJournalEntryReactor
  alias Backfill.Provenance.Adapters.ManualJournalEntry, as: ManualJournalAdapter
  alias Backfill.Provenance.Codecs.ManualJournalEntry, as: ManualJournalCodec
  alias Backfill.Provenance.{ResourceWriter, ResourceWriterStep}
  alias Backfill.Resources.Finance.JournalEntry

  @behaviour Backfill.Provenance.ResourceSpec

  @impl true
  def resource_id, do: :journal_entry

  @impl true
  def resource, do: JournalEntry

  @impl true
  def reactor, do: ManualJournalEntryReactor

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
  def document_type, do: "finance.manual_journal_entry"

  @impl true
  def event_scope, do: "manual_journal_entry"

  @impl true
  def actor_actions,
    do: [:create, :update_draft, :post, :update_memo, :delete_draft, :reverse]

  @impl true
  def codec, do: ManualJournalCodec

  @impl true
  def adapter, do: ManualJournalAdapter

  @impl true
  def writer, do: ResourceWriter
end
