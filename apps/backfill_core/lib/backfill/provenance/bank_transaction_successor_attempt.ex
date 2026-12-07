# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.BankTransactionSuccessorAttempt do
  @moduledoc """
  Immutable actor-authenticated successor for a posted BankTransaction head.

  Successors form an exact predecessor chain while leaving the persisted posting
  target, edge, and root identities unchanged. The row itself is the bank-only
  command root; root/causation mutation IDs are deliberately absent.
  """

  use Ecto.Schema

  alias Backfill.Provenance.Digest

  @primary_key {:id, Ecto.UUID, autogenerate: false}
  @foreign_key_type Ecto.UUID

  schema "bank_transaction_successor_attempts" do
    field(:tenant_id, Ecto.UUID)
    field(:bank_transaction_id, Ecto.UUID)
    field(:mutation_group_id, Ecto.UUID)
    field(:legacy_baseline_id, Ecto.UUID)
    field(:posting_attempt_id, Ecto.UUID)
    field(:predecessor_attempt_id, Ecto.UUID)
    field(:action, Ecto.Enum, values: [:reconcile, :unreconcile, :amend])
    field(:group_kind, Ecto.Enum, values: [:ui, :api, :mcp])
    field(:authority, :map)
    field(:authority_digest, :string)
    field(:prior_bank_head, :map)
    field(:result_bank_head, :map)
    field(:delta, :map)
    field(:linked_target, :map)
    field(:accepted_at, :utc_datetime_usec)
    timestamps(updated_at: false, type: :utc_datetime_usec)
  end

  @doc "Checks the persisted evidence against the accepted authority digest."
  def valid_authority?(%{authority: %{"state" => state} = authority} = attempt)
      when is_map(state) do
    expected = %{
      "accepted_at" => DateTime.to_iso8601(attempt.accepted_at),
      "action" => Atom.to_string(attempt.action),
      "attempt_id" => attempt.id,
      "bank_transaction_id" => attempt.bank_transaction_id,
      "causation_mutation_id" => nil,
      "delta" => attempt.delta,
      "linked_target" => attempt.linked_target,
      "predecessor_attempt_id" => attempt.predecessor_attempt_id,
      "prior_bank_head" => attempt.prior_bank_head,
      "root_mutation_id" => nil
    }

    checks = [
      authority["kind"] == "bank_transaction_successor_authority",
      authority["schema_version"] == 1,
      attempt.authority_digest == authority["digest"],
      attempt.authority_digest ==
        Digest.component("bank-transaction-successor-authority", state),
      get_in(state, ["group", "id"]) == attempt.mutation_group_id,
      get_in(state, ["group", "tenant_id"]) == attempt.tenant_id,
      get_in(state, ["group", "group_kind"]) == Atom.to_string(attempt.group_kind),
      Enum.all?(expected, fn {field, value} -> state[field] == value end)
    ]

    Enum.all?(checks)
  end

  def valid_authority?(_attempt), do: false
end
