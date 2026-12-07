# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.Finance.Validations.SlotUniquenessValidation do
  @moduledoc """
  Validates that the slot is not already assigned to another active account.
  """
  @behaviour Ash.Resource.Validation

  alias Ash.Error.Changes.InvalidAttribute
  alias Backfill.Resources.Finance.Account

  require Ash.Query

  def init(opts), do: {:ok, opts}

  def supports(_opts), do: [Ash.Changeset]

  def has_validate?, do: true

  def has_batch_validate?, do: false

  def batch_callbacks?(_changesets_or_query, _opts, _context), do: true

  def atomic?, do: false

  def atomic(_changeset, _opts, _context),
    do: {:not_atomic, "#{inspect(__MODULE__)} does not implement `atomic/3`"}

  def validate(changeset, _opts, context) do
    slot = Ash.Changeset.get_attribute(changeset, :slot)

    # Skip validation if slot is nil
    case slot do
      nil ->
        :ok

      _ ->
        account_id = Ash.Changeset.get_data(changeset, :id)
        tenant_id = context.tenant || Ash.Changeset.get_attribute(changeset, :tenant_id)
        check_slot_uniqueness(slot, account_id, tenant_id)
    end
  end

  defp check_slot_uniqueness(slot, account_id, tenant_id) do
    # Check if another active account already has this slot
    # When account_id is nil (new record), check all accounts with this slot
    # When account_id is set (update), exclude the current account from the check
    query =
      Account
      |> Ash.Query.filter(tenant_id == ^tenant_id and slot == ^slot and active == true)
      |> maybe_exclude_self(account_id)

    case Ash.read_one(query, tenant: tenant_id) do
      {:ok, nil} ->
        :ok

      {:ok, other_account} ->
        {:error,
         InvalidAttribute.exception(
           field: :slot,
           message:
             "is already assigned to account \"#{other_account.name}\" (#{other_account.code}). Clear it from that account first.",
           value: slot
         )}

      {:error, _} ->
        # If we can't check, let the DB constraint handle it
        :ok
    end
  end

  defp maybe_exclude_self(query, nil), do: query
  defp maybe_exclude_self(query, account_id), do: Ash.Query.filter(query, id != ^account_id)
end
