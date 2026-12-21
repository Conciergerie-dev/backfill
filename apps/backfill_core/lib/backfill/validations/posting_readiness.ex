# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Validations.PostingReadiness do
  @moduledoc """
  Validates that required account slots are configured before allowing approval.

  This prevents documents from being approved when the async journal entry
  creation would fail due to missing slot assignments.

  ## Expense and purchase special cases

  For expenses, the "expense" and "cash" slots are only required when the
  document doesn't already have a line-level account set:
  - Skips "expense" slot if `expense_account_id` is set on the record
  - Skips "cash" slot if `payment_account_id` is set on the record

  For vendor bills and vendor credits, skips the default "expense" slot when
  their latest `CanonicalVersion` has charge lines that all carry an explicit
  `account_id`, and requires `"tax_recoverable"` only when the effective VAT
  deduction rate for the document's `vat_allocation` is positive.
  """
  use Ash.Resource.Validation

  import Ecto.Query

  alias Ash.Error.Changes.InvalidAttribute
  alias Backfill.Policies.Config
  alias Backfill.Repo
  alias Backfill.Resources.{CanonicalVersion, Tenant}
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
    lines_result = latest_lines(tenant_id, document_type, changeset.data)

    required =
      @required_slots
      |> Map.get(document_type, [])
      |> filter_required_slots(document_type, changeset, lines_result)

    with {:ok, required} <- vat_slots(required, document_type, changeset, tenant_id, lines_result) do
      if required == [] do
        :ok
      else
        account_map = Config.account_map_for_tenant(tenant_id)
        check_slots(required, account_map)
      end
    end
  end

  # Fork: a purchase carrying VAT needs the company's deduction choice, and "tax_recoverable"
  # only when its effective deduction rate (accounting for vat_allocation) is > 0.
  defp vat_slots(required, document_type, changeset, tenant_id, lines_result)
       when document_type in ~w(vendor_bill vendor_credit) do
    if purchase_carries_vat?(changeset.data, lines_result) do
      allocation = get_in(Map.get(changeset.data, :metadata) || %{}, ["vat_allocation"])
      vat_slots_for_deduction(required, tenant_id, allocation)
    else
      {:ok, required}
    end
  end

  defp vat_slots(required, _document_type, _changeset, _tenant_id, _lines_result),
    do: {:ok, required}

  defp vat_slots_for_deduction(required, tenant_id, allocation) do
    case Deduction.rate(Deduction.setting(vat_settings(tenant_id)), allocation) do
      {:error, :vat_deduction_unset} ->
        {:error,
         InvalidAttribute.exception(
           field: :approval_status,
           message:
             "Choose whether this company deducts VAT in Settings > Accounting before posting."
         )}

      {:ok, rate} ->
        if Decimal.compare(rate, 0) == :gt,
          do: {:ok, required ++ ["tax_recoverable"]},
          else: {:ok, required}
    end
  end

  defp purchase_carries_vat?(data, :no_version) do
    tax = Map.get(data, :tax_amount)
    not (is_nil(tax) or Decimal.equal?(tax, 0))
  end

  defp purchase_carries_vat?(data, {:ok, lines}) do
    Deduction.carries_vat?(lines, Map.get(data, :tax_amount), Map.get(data, :total_amount))
  end

  defp latest_lines(tenant_id, document_type, %{id: document_id})
       when document_type in ~w(vendor_bill vendor_credit) and is_binary(tenant_id) and
              is_binary(document_id) do
    query =
      from(row in CanonicalVersion,
        where:
          row.tenant_id == ^tenant_id and row.document_id == ^document_id and row.latest == true,
        select: row.payload
      )

    case Repo.with_tenant(tenant_id, fn -> Repo.all(query) end) do
      [payload | _] -> {:ok, Map.get(payload || %{}, "lines") || []}
      [] -> :no_version
    end
  end

  defp latest_lines(_tenant_id, _document_type, _data), do: :no_version

  defp vat_settings(tenant_id) do
    # tenants is row-level secured: read it inside the company's own context.
    case Repo.with_tenant(tenant_id, fn -> Repo.get(Tenant, tenant_id) end) do
      %Tenant{vat_settings: settings} -> settings
      nil -> nil
    end
  end

  # For expenses, skip slots when the record already has a direct account set
  defp filter_required_slots(slots, "expense", changeset, _lines_result) do
    data = changeset.data

    slots
    |> maybe_skip_slot("expense", data.expense_account_id)
    |> maybe_skip_slot("cash", data.payment_account_id)
  end

  # For vendor bills and vendor credits, skip the default "expense" slot when every charge line
  # carries an explicit account_id
  defp filter_required_slots(slots, document_type, _changeset, {:ok, lines})
       when document_type in ~w(vendor_bill vendor_credit) do
    if Deduction.needs_default_expense_slot?(lines),
      do: slots,
      else: List.delete(slots, "expense")
  end

  defp filter_required_slots(slots, _document_type, _changeset, _lines_result), do: slots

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
