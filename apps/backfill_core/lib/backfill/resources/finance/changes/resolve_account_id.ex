# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.Finance.Changes.ResolveAccountId do
  @moduledoc """
  Legacy compatibility fallback for journal entry line creation.

  Canonical/web/API/import boundaries must provide `account_id`. This
  change exists only for older internal resource callers that still provide
  `account_code` without `account_id`. When `account_code` is set but
  `account_id` is not, we look up the account by code and set `account_id`.

  This preserves:
  - account_id: FK for referential integrity
  - account_code: Snapshot at posting time for audit trail
  """
  use Ash.Resource.Change

  alias Backfill.Resources.Finance.Account
  require Ash.Query

  @impl true
  def change(changeset, _opts, _context) do
    account_code = Ash.Changeset.get_attribute(changeset, :account_code)
    account_id = Ash.Changeset.get_attribute(changeset, :account_id)
    tenant_id = Ash.Changeset.get_attribute(changeset, :tenant_id)

    # Legacy compatibility only; canonical boundaries validate account_id before persistence.
    if account_code && is_nil(account_id) && tenant_id do
      case resolve_account_id(account_code, tenant_id) do
        {:ok, resolved_id} ->
          Ash.Changeset.force_change_attribute(changeset, :account_id, resolved_id)

        {:error, _reason} ->
          # Account not found - add error since account_id is required
          Ash.Changeset.add_error(changeset,
            field: :account_code,
            message:
              "Account with code '#{account_code}' not found. Import your Chart of Accounts or create an account with this code."
          )
      end
    else
      changeset
    end
  end

  defp resolve_account_id(account_code, tenant_id) do
    Account
    |> Ash.Query.filter(code == ^account_code)
    |> Ash.Query.limit(1)
    |> Ash.read_one(tenant: tenant_id)
    |> case do
      {:ok, %Account{id: id}} -> {:ok, id}
      {:ok, nil} -> {:error, :not_found}
      {:error, reason} -> {:error, reason}
    end
  end
end
