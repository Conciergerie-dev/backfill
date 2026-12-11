# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Policies.VendorCreditPack do
  @moduledoc """
  Policy Pack to transform vendor credit canonical documents into journal entries.

  Creates balanced journal entries for credits received from vendors:
  - Accounts Payable debit (reduces liability)
  - Expense credit (reduces expense/contra expense)

  Vendor credits reduce amounts owed to suppliers, typically issued for
  returned goods, pricing adjustments, or service credits.
  """

  @behaviour Backfill.Policies.Registry

  alias Backfill.Policies.AccountResolver
  alias Backfill.Policies.CreditApplicationGuard
  alias Backfill.Policies.DimensionExtractor
  alias Backfill.Policies.VatPurchaseLines

  import Backfill.Policies.PackHelpers

  @impl true
  def execute(canonical_version, config) do
    with :ok <- validate_canonical(canonical_version),
         :ok <-
           CreditApplicationGuard.validate(
             canonical_version,
             "bill_id",
             "applied_document_currency"
           ),
         {:ok, account_map} <- resolve_account_codes(config),
         {:ok, entry_attrs} <- build_journal_entry(canonical_version, account_map),
         {:ok, lines} <- build_journal_lines(canonical_version, account_map, config),
         :ok <- validate_balance(lines) do
      {:ok,
       %{
         entry: entry_attrs,
         lines: declare_valuation_with_residual(lines, canonical_version, config)
       }}
    end
  end

  defp resolve_account_codes(config) do
    map = validate_account_map(config)
    validate_required_slots(map, ["ap"])
  end

  defp build_journal_entry(canonical_version, _account_map) do
    vendor_name =
      get_in(canonical_version.payload, ["vendor", "name"]) ||
        get_in(canonical_version.payload, ["vendor_name"]) ||
        "Unknown Vendor"

    {:ok,
     %{
       entry_date: entry_date(canonical_version),
       memo: "Vendor Credit from #{vendor_name}",
       status: :draft
     }}
  end

  defp build_journal_lines(canonical_version, account_map, config) do
    lines = []

    # AP debit line (reduces liability)
    ap_line = build_ap_line(canonical_version, account_map)
    lines = [ap_line | lines]

    # Expense credit lines from line items
    expense_lines = build_expense_lines(canonical_version, account_map, config)
    lines = lines ++ expense_lines

    # Fork: the credited VAT leaves tax_recoverable in the same proportion it entered it.
    vat_lines =
      VatPurchaseLines.build(
        canonical_version,
        config,
        account_map,
        :credit,
        first_account(expense_lines, account_map)
      )

    lines = lines ++ vat_lines

    # Post-resolution nil check: ensure every line has an account_id
    validate_resolved_accounts(lines)

    # Add line numbers
    lines_with_numbers =
      lines
      |> Enum.with_index(1)
      |> Enum.map(fn {line, idx} -> Map.put(line, :line_number, idx) end)

    {:ok, lines_with_numbers}
  end

  defp first_account([%{account_id: account_id} | _], _map) when not is_nil(account_id),
    do: account_id

  defp first_account(_lines, account_map), do: get_in(account_map, ["expense", :id])

  defp build_ap_line(canonical_version, account_map) do
    total = get_total_amount(canonical_version)

    %{
      account_id: get_in(account_map, ["ap", :id]),
      debit_amount: total,
      credit_amount: nil,
      source_version_id: canonical_version.id,
      source_line_id: nil,
      dimensions: build_dimensions(canonical_version),
      memo: "Accounts Payable (Credit)"
    }
  end

  defp build_expense_lines(canonical_version, account_map, config) do
    all_lines = get_all_lines(canonical_version)
    lines = Enum.filter(all_lines, &expense_line?/1)

    tenant_id = config[:tenant_id] || Map.get(canonical_version, :tenant_id)

    case lines do
      [] ->
        build_fallback_expense_lines(canonical_version, account_map, all_lines)

      lines ->
        build_expense_lines_from_valid_lines(
          canonical_version,
          account_map,
          config,
          tenant_id,
          lines
        )
    end
  end

  # Fork: the fallback charge is the total minus the tax lines, which post on their own.
  defp build_fallback_expense_lines(canonical_version, account_map, all_lines) do
    taxes =
      all_lines
      |> Enum.filter(&(to_string(get_line_field(&1, :line_type)) == "tax"))
      |> Enum.map(&get_line_amount/1)
      |> Enum.reduce(Decimal.new(0), &Decimal.add/2)

    amount = Decimal.sub(get_total_amount(canonical_version), taxes)
    slot_id = get_in(account_map, ["expense", :id])

    if zero_decimal?(amount),
      do: [],
      else: [build_expense_line(canonical_version, amount, nil, "Expense (Credit)", nil, slot_id)]
  end

  defp build_expense_lines_from_valid_lines(
         canonical_version,
         account_map,
         config,
         tenant_id,
         lines
       ) do
    item_cache = AccountResolver.cache_for_lines(config, tenant_id, lines)

    Enum.map(lines, fn line ->
      amount = get_line_amount(line)
      description = get_line_field(line, :description) || "Expense (Credit)"
      account_key = account_key_for_line_type(get_line_field(line, :line_type))
      account_role = if account_key == "inventory", do: :asset, else: :expense
      slot_id = get_in(account_map, [account_key, :id]) || get_in(account_map, ["expense", :id])

      resolved_account_id =
        AccountResolver.resolve(line, account_role, slot_id, item_cache: item_cache)

      build_expense_line(
        canonical_version,
        amount,
        source_line_id(line),
        description,
        line,
        resolved_account_id
      )
    end)
  end

  defp expense_line?(line) do
    line_type = get_line_field(line, :line_type)
    line_type = if is_atom(line_type), do: Atom.to_string(line_type), else: line_type

    line_type in [
      "expense",
      "inventory",
      "item",
      "line_item",
      "product",
      "service",
      "shipping",
      nil
    ]
  end

  defp account_key_for_line_type(line_type) when line_type in ["inventory", :inventory],
    do: "inventory"

  defp account_key_for_line_type(line_type) when line_type in ["shipping", :shipping],
    do: "shipping_cost"

  defp account_key_for_line_type(_), do: "expense"

  defp build_expense_line(
         canonical_version,
         amount,
         source_line_id,
         memo,
         line,
         resolved_account_id
       ) do
    dimensions =
      if line do
        DimensionExtractor.build_line_dimensions(canonical_version, line)
      else
        DimensionExtractor.build_header_line_dimensions(canonical_version)
      end

    %{
      account_id: resolved_account_id,
      debit_amount: nil,
      credit_amount: amount,
      source_version_id: canonical_version.id,
      source_line_id: source_line_id,
      dimensions: dimensions,
      memo: memo
    }
  end

  defp source_line_id(line) do
    get_line_field(line, :line_ref) ||
      get_line_field(line, :line_key) ||
      get_line_field(line, :source_line_ref) ||
      get_line_field(line, :id)
  end

  defp build_dimensions(canonical_version) do
    context = %{}

    # Include vendor reference if available
    vendor_id = get_in(canonical_version.payload, ["vendor_id"])
    context = if vendor_id, do: Map.put(context, "vendor_id", vendor_id), else: context

    # Include original bill reference if available
    bill_id = get_in(canonical_version.payload, ["bill_id"])
    context = if bill_id, do: Map.put(context, "bill_id", bill_id), else: context

    DimensionExtractor.build_header_line_dimensions(canonical_version, context)
  end
end
