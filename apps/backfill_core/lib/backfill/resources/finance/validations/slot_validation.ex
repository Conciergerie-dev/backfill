# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.Finance.Validations.SlotValidation do
  @moduledoc """
  Validates that the slot attribute contains a valid semantic slot value.
  """
  use Ash.Resource.Validation

  alias Ash.Error.Changes.InvalidAttribute

  @valid_slots ~w(ar ap revenue cash bank credit_card owner_equity stripe_clearing stripe_fees tax tax_recoverable
                  refund_expense dispute_expense expense inventory discount shipping_income
                  shipping_cost cogs opening_balance_equity realized_fx_gain realized_fx_loss
                  unrealized_fx_gain unrealized_fx_loss)

  @impl true
  def validate(changeset, _opts, _context) do
    case Ash.Changeset.get_attribute(changeset, :slot) do
      nil ->
        :ok

      slot when slot in @valid_slots ->
        :ok

      invalid_slot ->
        {:error,
         InvalidAttribute.exception(
           field: :slot,
           message: "must be one of: #{Enum.join(@valid_slots, ", ")}",
           value: invalid_slot
         )}
    end
  end
end
