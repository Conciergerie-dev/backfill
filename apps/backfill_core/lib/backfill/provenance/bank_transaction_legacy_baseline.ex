# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.BankTransactionLegacyBaseline do
  @moduledoc """
  Immutable, non-causal baseline admitted for one legacy posted bank row.

  A baseline authenticates only the exact row and UUID-addressed account reads
  observed before the first actor command. It has no actor, mutation group,
  root mutation, or causation fields and must never be interpreted as proof
  that the bank row caused its historical linked document or journal.
  """

  use Ecto.Schema

  alias Backfill.Provenance.Digest

  @primary_key {:id, Ecto.UUID, autogenerate: false}
  @foreign_key_type Ecto.UUID

  schema "bank_transaction_legacy_baselines" do
    field(:tenant_id, Ecto.UUID)
    field(:bank_transaction_id, Ecto.UUID)
    field(:bank_head, :map)
    field(:bank_account_read, :map)
    field(:account_reads, {:array, :map})
    field(:linked_target, :map)
    field(:classification, Ecto.Enum, values: [:legacy_unattributed])
    field(:authority_digest, :string)
    field(:recorded_at, :utc_datetime_usec)
    timestamps(updated_at: false, type: :utc_datetime_usec)
  end

  @doc "Checks the persisted evidence against the accepted authority digest."
  def valid_authority?(baseline) do
    state = %{
      "account_reads" => baseline.account_reads,
      "bank_account_read" => baseline.bank_account_read,
      "bank_head" => baseline.bank_head,
      "classification" => "legacy_unattributed",
      "linked_target" => baseline.linked_target,
      "tenant_id" => baseline.tenant_id
    }

    baseline.classification == :legacy_unattributed and
      baseline.authority_digest == Digest.component("bank-transaction-legacy-baseline", state)
  end
end
