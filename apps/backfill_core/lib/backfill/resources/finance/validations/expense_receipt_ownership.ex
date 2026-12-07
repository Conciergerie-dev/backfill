# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.Finance.Validations.ExpenseReceiptOwnership do
  @moduledoc "Ensures a receipt key belongs to the expense receiving it."
  use Ash.Resource.Validation

  alias Ash.Changeset
  alias Ash.Error.Changes.InvalidAttribute
  alias Backfill.Attachments.StorageKey

  @impl true
  def validate(changeset, _opts, _context) do
    key = Changeset.get_attribute(changeset, :receipt_storage_path)
    tenant_id = Changeset.get_attribute(changeset, :tenant_id)
    expense_id = Changeset.get_attribute(changeset, :id)

    if is_nil(key) or StorageKey.belongs_to_record?(key, tenant_id, "expense", expense_id) do
      :ok
    else
      {:error,
       InvalidAttribute.exception(
         field: :receipt_storage_path,
         message: "must belong to this expense and tenant"
       )}
    end
  end
end
