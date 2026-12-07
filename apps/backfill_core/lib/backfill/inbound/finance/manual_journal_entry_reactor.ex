# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.Finance.ManualJournalEntryReactor do
  @moduledoc "Compiled shared-writer entrypoint for authenticated manual JournalEntry commands."

  use Ash.Reactor

  alias Backfill.Canonical.JournalEntry
  alias Backfill.Contracts.Canonical.JournalEntry, as: JournalEntryContract
  alias Backfill.Contracts.Validator
  alias Backfill.Inbound.Payloads.JournalEntry, as: JournalEntryPayload

  alias Backfill.Provenance.{
    MutationContext,
    MutationEventContext,
    ResourceReactor,
    ResourceWriterStep
  }

  alias Backfill.Provenance.Specs.ManualJournalEntry, as: ManualJournalSpec

  @behaviour ResourceReactor

  input(:tenant)
  input(:payload)

  step :validate_payload do
    argument(:payload, input(:payload))
    run(&validate_payload/2)
  end

  step :build_canonical do
    argument(:validated, result(:validate_payload))
    run(&build_canonical/2)
  end

  step :validate_canonical do
    argument(:validated, result(:validate_payload))
    run(&validate_canonical/2)
  end

  step :persist, {ResourceWriterStep, spec: ManualJournalSpec} do
    argument(:tenant, input(:tenant))
    argument(:canonical, result(:build_canonical))
    argument(:payload_map, result(:validate_canonical))
  end

  defp validate_payload(%{payload: payload}, _ctx) do
    with {:ok, validated} <- JournalEntryPayload.validate(payload),
         canonical = JournalEntry.from_payload(validated),
         canonical_map = JournalEntry.to_map(canonical),
         :ok <- Validator.validate(JournalEntryContract, canonical_map) do
      {:ok, %{canonical: canonical, canonical_map: canonical_map}}
    else
      {:error, {:invalid_payload, _errors}} = error -> error
      {:error, errors} when is_map(errors) -> {:error, {:invalid_contract, errors}}
    end
  end

  defp build_canonical(%{validated: %{canonical: canonical}}, _ctx), do: {:ok, canonical}

  defp validate_canonical(%{validated: %{canonical_map: canonical_map}}, _ctx),
    do: {:ok, canonical_map}

  @impl ResourceReactor
  def __resource_writer_step__, do: ManualJournalSpec.reactor_entrypoint()

  def persist(
        args,
        %{
          mutation_context: %MutationContext{},
          mutation_event: %MutationEventContext{}
        } = ctx
      ),
      do: ResourceWriterStep.dispatch(ManualJournalSpec, args, ctx)

  def persist(_args, _ctx),
    do: {:error, {:persistence_failed, :manual_journal_mutation_context_required}}

  @impl ResourceReactor
  def persist_legacy(_args, _ctx),
    do: {:error, {:persistence_failed, :manual_journal_legacy_writer_forbidden}}
end
