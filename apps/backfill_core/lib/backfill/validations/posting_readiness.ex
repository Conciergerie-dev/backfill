# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Validations.PostingReadiness do
  @moduledoc """
  Validates that required account slots are configured before allowing approval.

  This prevents documents from being approved when the async journal entry
  creation would fail due to missing slot assignments.

  ## Expense special case

  For expenses, the "expense" and "cash" slots are only required when the
  document doesn't already have a line-level account set:
  - Skips "expense" slot if `expense_account_id` is set on the record
  - Skips "cash" slot if `payment_account_id` is set on the record

  Other document types always require their slots.
  """
  use Ash.Resource.Validation

  alias Ash.Error.Changes.InvalidAttribute
  alias Backfill.Policies.Config
  alias Backfill.Repo
  alias Backfill.Resources.Tenant
  alias Backfill.Vat.Deduction

  @required_slots %{
    "invoice" => ["ar", "revenue"],
    "vendor_bill" => ["expense", "ap"],
    "expense" => ["expense", "cash"],
    "sales_receipt" => ["cash", "revenue"],
    "credit_memo" => ["ar", "revenue"],
    "vendor_credit" => ["ap", "expense"]
  }

  @impl true
  def init(opts) do
    case Keyword.fetch(opts, :document_type) do
      {:ok, type} when is_binary(type) -> {:ok, opts}
      _ -> {:error, "document_type option is required and must be a string"}
    end
  end

  @impl true
  def validate(changeset, opts, context) do
    document_type = Keyword.fetch!(opts, :document_type)
    tenant_id = context.tenant || changeset.tenant

    required = Map.get(@required_slots, document_type, [])
    required = filter_required_slots(required, document_type, changeset)

    with {:ok, required} <- vat_slots(required, document_type, changeset, tenant_id) do
      if required == [] do
        :ok
      else
        account_map = Config.account_map_for_tenant(tenant_id)
        check_slots(required, account_map)
      end
    end
  end

  # Fork: a purchase carrying VAT needs the company's deduction choice, and its account unless "none".
  defp vat_slots(required, document_type, changeset, tenant_id)
       when document_type in ~w(vendor_bill vendor_credit) do
    tax = Map.get(changeset.data, :tax_amount)

    if is_nil(tax) or Decimal.equal?(tax, 0) do
      {:ok, required}
    else
      case Deduction.setting(vat_settings(tenant_id)) do
        :unset ->
          {:error,
           InvalidAttribute.exception(
             field: :approval_status,
             message:
               "Choose whether this company deducts VAT in Settings > Accounting before posting."
           )}

        :none ->
          {:ok, required}

        _ ->
          {:ok, required ++ ["tax_recoverable"]}
      end
    end
  end

  defp vat_slots(required, _document_type, _changeset, _tenant_id), do: {:ok, required}

  defp vat_settings(tenant_id) do
    # tenants is row-level secured: read it inside the company's own context.
    case Repo.with_tenant(tenant_id, fn -> Repo.get(Tenant, tenant_id) end) do
      %Tenant{vat_settings: settings} -> settings
      nil -> nil
    end
  end

  # For expenses, skip slots when the record already has a direct account set
  defp filter_required_slots(slots, "expense", changeset) do
    data = changeset.data

    slots
    |> maybe_skip_slot("expense", data.expense_account_id)
    |> maybe_skip_slot("cash", data.payment_account_id)
  end

  defp filter_required_slots(slots, _document_type, _changeset), do: slots

  defp maybe_skip_slot(slots, slot, value) when is_binary(value) and value != "" do
    List.delete(slots, slot)
  end

  defp maybe_skip_slot(slots, _slot, _nil_value), do: slots

  defp check_slots(required, account_map) do
    missing =
      Enum.filter(required, fn slot ->
        case Map.get(account_map, slot) do
          %{id: id} when is_binary(id) -> false
          _ -> true
        end
      end)

    if missing == [] do
      :ok
    else
      slot_names = Enum.map_join(missing, ", ", &"'#{&1}'")

      {:error,
       InvalidAttribute.exception(
         field: :approval_status,
         message:
           "Cannot post: missing account for #{slot_names}. Assign accounts in Settings > Accounting."
       )}
    end
  end
end
