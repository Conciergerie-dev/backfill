# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbox.DocumentApproval.QontoMatch do
  @moduledoc """
  Fork: resolves the Qonto bank transaction linked to an uploaded document and determines
  how document approval should reconcile with it.
  """

  import Ecto.Query

  alias Backfill.Domains.Banking
  alias Backfill.Repo
  alias Backfill.Resources.{CanonicalVersion, DocumentEdge}
  alias Backfill.Resources.Finance.{BankTransaction, BillPayment, Expense, Vendor, VendorBill}
  alias Backfill.Vat.Deduction

  @pending_outflow_types [
    nil,
    "",
    "other",
    "expense",
    "bank_fee",
    "credit_card_charge",
    "bill_payment"
  ]

  @type match_result ::
          {:pending, BankTransaction.t()}
          | {:posted_expense, BankTransaction.t(), Expense.t()}
          | {:reconciled_expense, BankTransaction.t(), Expense.t()}
          | {:bill_payment, BankTransaction.t(), VendorBill.t()}

  @type preview :: %{
          transaction: BankTransaction.t(),
          action:
            :attach_expense
            | :vat_switch
            | :vat_deduction_unset
            | :attach_bill
            | :link_pending,
          target: Expense.t() | VendorBill.t() | nil
        }

  @doc "Returns the matched VendorBill UUID stored in a pending transaction's metadata, or nil."
  @spec matched_vendor_bill_id(map() | nil) :: Ecto.UUID.t() | nil
  def matched_vendor_bill_id(%{metadata: metadata}) when is_map(metadata) do
    cast_uuid(metadata["matched_vendor_bill_id"])
  end

  def matched_vendor_bill_id(_txn), do: nil

  @doc "Returns the linked Qonto BankTransaction UUID from an upload's metadata, or nil."
  @spec bank_transaction_id(map() | nil) :: Ecto.UUID.t() | nil
  def bank_transaction_id(%{meta: meta}) when is_map(meta) do
    cast_uuid(get_in(meta, ["qonto", "bank_transaction_id"]))
  end

  def bank_transaction_id(_upload), do: nil

  @doc """
  Resolves and strictly validates the Qonto bank transaction linked to `upload`.

  Pass `lock?: true` inside an approval transaction to lock the `BankTransaction` row
  (`FOR UPDATE`) before branching on its status.
  """
  @spec resolve(Ecto.UUID.t(), map() | nil, term(), String.t() | nil, keyword()) ::
          {:ok, match_result()} | :none
  def resolve(tenant_id, upload, total_amount, currency, opts \\ []) do
    lock? = Keyword.get(opts, :lock?, false)

    with txn_id when is_binary(txn_id) <- bank_transaction_id(upload),
         {:ok, validated_total} <- positive_decimal(total_amount),
         expected_currency when is_binary(expected_currency) <- normalize_currency(currency),
         %BankTransaction{} = txn <- fetch_transaction(tenant_id, txn_id, lock?),
         true <- eligible_transaction?(txn, validated_total, expected_currency) do
      classify_transaction(tenant_id, txn)
    else
      _ineligible -> :none
    end
  end

  @doc """
  Evaluates whether a purchase document carries deductible VAT for `tenant`.

  Returns `:no_deductible_vat` when the document carries no VAT or the deductible rate is 0,
  `:deductible_vat` when the deductible rate is strictly positive, or
  `{:error, :vat_deduction_unset}` when the document carries VAT and the company has not
  configured its VAT deduction setting.
  """
  @spec deductible_vat_decision(map(), [map()] | nil, String.t() | nil, term(), term()) ::
          :deductible_vat | :no_deductible_vat | {:error, :vat_deduction_unset}
  def deductible_vat_decision(
        tenant,
        lines,
        vat_allocation \\ "shared",
        tax_amount \\ nil,
        total_amount \\ nil
      ) do
    if carries_vat?(lines, tax_amount, total_amount) do
      deductible_rate_decision(tenant.vat_settings, vat_allocation)
    else
      :no_deductible_vat
    end
  end

  defp deductible_rate_decision(vat_settings, vat_allocation) do
    case Deduction.rate(Deduction.setting(vat_settings), vat_allocation) do
      {:error, :vat_deduction_unset} ->
        {:error, :vat_deduction_unset}

      {:ok, rate} ->
        if Decimal.compare(rate, 0) == :gt, do: :deductible_vat, else: :no_deductible_vat
    end
  end

  @doc """
  True when the purchase carries VAT that `VatPurchaseLines` will split: either a non-zero
  `line_type == "tax"` line, or a positive header `tax_amount` outside HT charge lines
  (matching `lines + tax == total`).
  """
  @spec carries_vat?([map()] | nil, term(), term()) :: boolean()
  def carries_vat?(lines, tax_amount \\ nil, total_amount \\ nil) do
    has_tax_line?(lines) or header_outside_lines?(lines, tax_amount, total_amount)
  end

  defp has_tax_line?(lines) do
    lines
    |> List.wrap()
    |> Enum.any?(fn line ->
      tax_line?(line) and non_zero?(line["amount"] || line[:amount])
    end)
  end

  defp header_outside_lines?(lines, tax_amount, total_amount) do
    charges = Enum.reject(List.wrap(lines), &tax_line?/1)

    positive_decimal?(tax_amount) and
      not is_nil(total_amount) and
      charges != [] and
      header_matches_total?(charges, tax_amount, total_amount)
  end

  defp header_matches_total?(charges, tax_amount, total_amount) do
    with {:ok, header_tax} <- Decimal.cast(tax_amount),
         {:ok, total} <- Decimal.cast(total_amount) do
      charges
      |> Enum.reduce(header_tax, &add_line_amount/2)
      |> Decimal.equal?(total)
    else
      _other -> false
    end
  end

  defp add_line_amount(line, acc) do
    case Decimal.cast(line["amount"] || line[:amount] || 0) do
      {:ok, amount} -> Decimal.add(acc, amount)
      :error -> acc
    end
  end

  defp tax_line?(line), do: to_string(line["line_type"] || line[:line_type]) == "tax"

  @doc """
  Read-only preview of the Qonto reconciliation action for the Inbox review UI.
  """
  @spec preview(
          map(),
          map() | nil,
          term(),
          String.t() | nil,
          [map()] | nil,
          String.t() | nil,
          term()
        ) ::
          preview() | nil
  def preview(
        tenant,
        upload,
        total_amount,
        currency,
        lines,
        vat_allocation \\ "shared",
        tax_amount \\ nil
      ) do
    Repo.with_tenant(tenant.id, fn ->
      case resolve(tenant.id, upload, total_amount, currency, lock?: false) do
        :none ->
          nil

        {:ok, {:pending, txn}} ->
          %{transaction: txn, action: :link_pending, target: nil}

        {:ok, {:reconciled_expense, txn, expense}} ->
          %{transaction: txn, action: :attach_expense, target: expense}

        {:ok, {:bill_payment, txn, bill}} ->
          %{transaction: txn, action: :attach_bill, target: bill}

        {:ok, {:posted_expense, txn, expense}} ->
          preview_posted_expense(tenant, txn, expense, %{
            lines: lines,
            vat_allocation: vat_allocation,
            tax_amount: tax_amount,
            total_amount: total_amount
          })
      end
    end)
  end

  defp preview_posted_expense(tenant, txn, expense, vat) do
    action =
      case deductible_vat_decision(
             tenant,
             vat.lines,
             vat.vat_allocation,
             vat.tax_amount,
             vat.total_amount
           ) do
        :no_deductible_vat -> :attach_expense
        :deductible_vat -> :vat_switch
        {:error, :vat_deduction_unset} -> :vat_deduction_unset
      end

    %{transaction: txn, action: action, target: expense}
  end

  defp fetch_transaction(tenant_id, txn_id, lock?) do
    query =
      BankTransaction
      |> where([t], t.tenant_id == ^tenant_id and t.id == ^txn_id)

    query = if lock?, do: lock(query, "FOR UPDATE"), else: query
    Repo.one(query)
  end

  defp eligible_transaction?(%BankTransaction{} = txn, validated_total, expected_currency) do
    txn.status in [:pending, :posted, :reconciled] and
      is_struct(txn.amount, Decimal) and
      Decimal.negative?(txn.amount) and
      Decimal.compare(Decimal.abs(txn.amount), validated_total) == :eq and
      normalize_currency(txn.currency) == expected_currency
  end

  defp classify_transaction(tenant_id, %BankTransaction{status: :pending} = txn) do
    if txn.transaction_type in @pending_outflow_types do
      classify_pending_transaction(tenant_id, txn)
    else
      :none
    end
  end

  defp classify_transaction(tenant_id, %BankTransaction{status: status} = txn)
       when status in [:posted, :reconciled] do
    case linked_target(tenant_id, txn) do
      {:expense, expense_id, edge_type} ->
        resolve_expense(tenant_id, txn, expense_id, edge_type)

      {:bill_payment, bill_payment_id} ->
        resolve_bill_payment(tenant_id, txn, bill_payment_id)

      :none ->
        :none
    end
  end

  defp classify_pending_transaction(
         tenant_id,
         %BankTransaction{transaction_type: "bill_payment"} = txn
       ) do
    case resolve_pending_matched_bill(tenant_id, txn) do
      %VendorBill{} = bill -> {:ok, {:bill_payment, txn, bill}}
      nil -> {:ok, {:pending, txn}}
    end
  end

  defp classify_pending_transaction(_tenant_id, txn), do: {:ok, {:pending, txn}}

  defp resolve_pending_matched_bill(tenant_id, txn) do
    with bill_id when is_binary(bill_id) <- matched_vendor_bill_id(txn) do
      VendorBill
      |> where(
        [b],
        b.tenant_id == ^tenant_id and b.id == ^bill_id and
          b.approval_status not in [:void, :rejected] and
          (is_nil(b.payment_status) or b.payment_status != :paid)
      )
      |> Repo.one()
    end
  end

  defp linked_target(tenant_id, txn) do
    linked_target_from_edge(tenant_id, txn) || linked_target_from_version(tenant_id, txn) || :none
  end

  defp linked_target_from_edge(tenant_id, txn) do
    attempt_id = get_in(txn.metadata || %{}, ["bank_mutation_attempt_id"])

    query =
      DocumentEdge
      |> where(
        [e],
        e.tenant_id == ^tenant_id and
          e.source_document_type == "bank_transaction" and
          e.source_document_id == ^txn.id and
          e.source_system == "bank_transaction_mutation" and
          fragment("COALESCE(?->>'application_status', 'active') = 'active'", e.metadata)
      )

    query =
      if is_binary(attempt_id) do
        where(query, [e], e.source_ref == ^attempt_id)
      else
        order_by(query, [e], desc: e.inserted_at)
      end

    case query |> limit(1) |> Repo.one() do
      %DocumentEdge{target_document_type: type, target_document_id: id, edge_type: edge_type} ->
        classify_document_type(type, id, edge_type)

      nil ->
        nil
    end
  end

  defp linked_target_from_version(_tenant_id, %{canonical_document_version_id: nil}), do: nil

  defp linked_target_from_version(tenant_id, %{canonical_document_version_id: version_id}) do
    CanonicalVersion
    |> where([v], v.tenant_id == ^tenant_id and v.id == ^version_id)
    |> Repo.one()
    |> case do
      %CanonicalVersion{document_type: type, document_id: id} ->
        # Without an active :causes DocumentEdge, treat expenses as attach-only to avoid double charges.
        classify_document_type(type, id, :matches)

      nil ->
        nil
    end
  end

  defp classify_document_type(type, id, edge_type) when type in ["expense", "finance.expense"],
    do: {:expense, id, edge_type}

  defp classify_document_type(type, id, _edge_type)
       when type in ["bill_payment", "finance.bill_payment"],
       do: {:bill_payment, id}

  defp classify_document_type(_type, _id, _edge_type), do: nil

  defp resolve_expense(tenant_id, txn, expense_id, edge_type) do
    Expense
    |> where(
      [e],
      e.tenant_id == ^tenant_id and e.id == ^expense_id and e.approval_status != :void
    )
    |> Repo.one()
    |> case do
      %Expense{} = expense ->
        # Only bank-created expenses (:causes) are voided on unpost; matched standalone expenses
        # (:matches) stay active on unpost, so they must never trigger a VAT switch.
        tag =
          if txn.status == :posted and edge_type == :causes,
            do: :posted_expense,
            else: :reconciled_expense

        {:ok, {tag, txn, expense}}

      nil ->
        :none
    end
  end

  defp resolve_bill_payment(tenant_id, txn, bill_payment_id) do
    bill_ids = settled_vendor_bill_ids(tenant_id, bill_payment_id)

    case bill_ids do
      [bill_id] ->
        VendorBill
        |> where(
          [b],
          b.tenant_id == ^tenant_id and b.id == ^bill_id and
            b.approval_status not in [:void, :rejected]
        )
        |> Repo.one()
        |> case do
          %VendorBill{} = bill -> {:ok, {:bill_payment, txn, bill}}
          nil -> :none
        end

      _zero_or_multiple ->
        :none
    end
  end

  defp settled_vendor_bill_ids(tenant_id, bill_payment_id) do
    edge_ids =
      DocumentEdge
      |> where(
        [e],
        e.tenant_id == ^tenant_id and
          e.source_document_type == "bill_payment" and
          e.source_document_id == ^bill_payment_id and
          e.target_document_type == "vendor_bill" and
          e.edge_type == :settles and
          fragment("COALESCE(?->>'application_status', 'active') = 'active'", e.metadata)
      )
      |> select([e], e.target_document_id)
      |> Repo.all()
      |> Enum.uniq()

    if edge_ids != [] do
      edge_ids
    else
      BillPayment
      |> where([p], p.tenant_id == ^tenant_id and p.id == ^bill_payment_id and p.status != :void)
      |> select([p], p.bill_id)
      |> Repo.one()
      |> cast_uuid()
      |> List.wrap()
    end
  end

  defp cast_uuid(value) when is_binary(value) do
    case Ecto.UUID.cast(value) do
      {:ok, uuid} -> uuid
      :error -> nil
    end
  end

  defp cast_uuid(_value), do: nil

  defp positive_decimal(value) when not is_nil(value) do
    case Decimal.cast(value) do
      {:ok, decimal} ->
        if Decimal.positive?(decimal), do: {:ok, decimal}, else: :error

      :error ->
        :error
    end
  end

  defp positive_decimal(_value), do: :error

  defp positive_decimal?(value), do: match?({:ok, _}, positive_decimal(value))

  defp non_zero?(nil), do: false

  defp non_zero?(amount) do
    case Decimal.cast(amount) do
      {:ok, decimal} -> not Decimal.equal?(decimal, 0)
      :error -> false
    end
  end

  @doc """
  Links a pending Qonto outflow transaction to a created/merged draft `VendorBill` as a
  `bill_payment` while clearing any prior rule-assigned accounts.
  """
  @spec link_pending_bank_transaction(Ecto.UUID.t(), BankTransaction.t(), Ecto.UUID.t(), term()) ::
          :ok | {:error, term()}
  def link_pending_bank_transaction(tenant_id, txn, bill_id, actor) do
    case VendorBill |> where([b], b.tenant_id == ^tenant_id and b.id == ^bill_id) |> Repo.one() do
      nil ->
        {:error, :document_approval_target_changed}

      %VendorBill{approval_status: status} when status in [:void, :rejected] ->
        :ok

      %VendorBill{payment_status: :paid} ->
        :ok

      %VendorBill{} = bill ->
        persist_pending_bill_link(tenant_id, txn, bill, actor)
    end
  end

  defp persist_pending_bill_link(tenant_id, txn, bill, actor) do
    vendor_uuid =
      resolve_vendor_uuid(tenant_id, bill.vendor_id,
        source_system: bill.source_system,
        connection_id: bill.connection_id
      )

    metadata =
      (txn.metadata || %{})
      |> Map.delete("matched_rule")
      |> Map.put("matched_vendor_bill_id", bill.id)

    case Banking.categorize_bank_transaction(
           txn,
           %{
             transaction_type: "bill_payment",
             vendor_id: vendor_uuid,
             expense_account_id: nil,
             expense_account_code: nil,
             revenue_account_id: nil,
             revenue_account_code: nil,
             transfer_account_id: nil,
             transfer_account_code: nil,
             metadata: metadata
           },
           tenant: tenant_id,
           actor: actor
         ) do
      {:ok, _updated} -> :ok
      {:error, _reason} = error -> error
    end
  end

  @doc "Resolves a vendor reference (UUID or source_id) to the tenant's Vendor UUID, or nil."
  @spec resolve_vendor_uuid(Ecto.UUID.t(), String.t() | nil, keyword()) :: Ecto.UUID.t() | nil
  def resolve_vendor_uuid(tenant_id, vendor_ref, opts \\ [])

  def resolve_vendor_uuid(_tenant_id, ref, _opts) when ref in [nil, ""], do: nil

  def resolve_vendor_uuid(tenant_id, vendor_ref, opts) when is_binary(vendor_ref) do
    Repo.with_tenant(tenant_id, fn ->
      do_resolve_vendor_uuid(tenant_id, vendor_ref, opts)
    end)
  end

  def resolve_vendor_uuid(_tenant_id, _vendor_ref, _opts), do: nil

  defp do_resolve_vendor_uuid(tenant_id, vendor_ref, opts) do
    case Ecto.UUID.cast(vendor_ref) do
      {:ok, uuid} ->
        if vendor_exists_by_id?(tenant_id, uuid),
          do: uuid,
          else: lookup_vendor_uuid_by_source(tenant_id, vendor_ref, opts)

      :error ->
        lookup_vendor_uuid_by_source(tenant_id, vendor_ref, opts)
    end
  end

  defp vendor_exists_by_id?(tenant_id, uuid) do
    Vendor
    |> where([v], v.tenant_id == ^tenant_id and v.id == ^uuid)
    |> Repo.exists?()
  end

  defp lookup_vendor_uuid_by_source(tenant_id, source_id, opts) do
    base = where(Vendor, [v], v.tenant_id == ^tenant_id and v.source_id == ^source_id)

    scoped =
      base
      |> maybe_filter_source_system(Keyword.get(opts, :source_system))
      |> maybe_filter_connection_id(Keyword.get(opts, :connection_id))

    unique_vendor_id(scoped) || unique_vendor_id(base)
  end

  defp maybe_filter_source_system(query, system) when is_binary(system) and system != "",
    do: where(query, [v], v.source_system == ^system)

  defp maybe_filter_source_system(query, _system), do: query

  defp maybe_filter_connection_id(query, conn_id) when is_binary(conn_id) and conn_id != "",
    do: where(query, [v], v.connection_id == ^conn_id)

  defp maybe_filter_connection_id(query, _conn_id), do: query

  defp unique_vendor_id(query) do
    case query |> select([v], v.id) |> limit(2) |> Repo.all() do
      [uuid] -> uuid
      _none_or_ambiguous -> nil
    end
  end

  defp normalize_currency(currency) when is_binary(currency) do
    case currency |> String.trim() |> String.upcase() do
      "" -> nil
      code -> code
    end
  end

  defp normalize_currency(_currency), do: nil
end
