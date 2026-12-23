# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbox.DocumentApproval.ExtractedBill do
  @moduledoc """
  Fork: turns an extracted purchase invoice or receipt into the vendor bill an API key
  approves as extracted, picks its expense account and finds the bills of the same purchase.

  A receipt is an already paid supplier invoice: both become a vendor bill, marked by `proof`
  so the bills still waiting for their real invoice can be found.
  """

  import Ecto.Query

  alias Backfill.Inbox.DocumentApproval.QontoMatch
  alias Backfill.Inbox.DocumentDirection
  alias Backfill.Repo
  alias Backfill.Resources.CanonicalVersion
  alias Backfill.Resources.Finance.{Account, BankTransaction, VendorBill}
  alias Backfill.Vat.{Amounts, Lines}

  # A receipt and its invoice rarely carry the same date: payment day versus issue day.
  @match_window_days 7

  @doc "The proof an extracted document gives, or `:document_type_not_supported`."
  @spec proof(map(), map()) :: {:ok, String.t()} | {:error, :document_type_not_supported}
  def proof(%{"document_type" => "receipt"}, _tenant), do: {:ok, "receipt"}

  def proof(%{"document_type" => "invoice"} = extracted, tenant) do
    case DocumentDirection.infer(extracted, tenant) do
      :purchase -> {:ok, "invoice"}
      :sale -> {:error, :document_type_not_supported}
    end
  end

  def proof(_extracted, _tenant), do: {:error, :document_type_not_supported}

  @doc "The vendor bill payload of an extracted document, as the inbox review would build it."
  @spec payload(map(), String.t(), map()) :: map()
  def payload(extracted, "invoice", tenant) do
    bill(
      extracted,
      extracted["vendor_name"],
      extracted["invoice_number"],
      currency(extracted, tenant),
      amount(extracted["total_amount"]),
      extracted["invoice_date"],
      extracted["due_date"],
      "invoice"
    )
  end

  def payload(extracted, "receipt", tenant) do
    bill(
      extracted,
      extracted["merchant_name"],
      nil,
      currency(extracted, tenant),
      amount(extracted["receipt_total"]),
      extracted["receipt_date"],
      nil,
      "receipt"
    )
  end

  defp bill(extracted, vendor_name, number, currency, total, bill_date, due_date, proof) do
    vat =
      Lines.build(
        Amounts.from_extraction(extracted, proof),
        currency,
        vendor_name || "Supplier bill"
      )

    %{
      "vendor_name" => vendor_name,
      "document_number" => number,
      "currency" => currency,
      "total_amount" => total,
      "subtotal" => vat.subtotal,
      "tax_amount" => vat.tax_amount,
      "bill_date" => bill_date,
      "due_date" => due_date,
      "metadata" => Map.put(vat.metadata, "proof", proof),
      "lines" =>
        vat.lines
        |> Enum.with_index(1)
        |> Enum.map(fn {line, n} -> Map.put(line, "line_key", "document-review-line-#{n}") end)
    }
  end

  defp currency(extracted, tenant) do
    case extracted["currency"] do
      code when is_binary(code) and code != "" -> String.upcase(code)
      _missing -> Map.get(tenant, :functional_currency) || "EUR"
    end
  end

  defp amount(value) when is_integer(value), do: value |> Decimal.new() |> Decimal.to_string()

  defp amount(value) when is_float(value),
    do: value |> Decimal.from_float() |> Decimal.round(2) |> Decimal.to_string()

  defp amount(value) when is_binary(value), do: value
  defp amount(_value), do: nil

  @doc """
  The expense account of the bill line: the line account of the vendor's latest approved bill,
  else the account of the linked bank transaction, else the line account of the vendor's latest
  bill, else the company's `expense` slot account.
  """
  @spec expense_account(String.t(), map() | nil, map() | nil) ::
          {:ok, String.t()} | {:error, :no_expense_account}
  def expense_account(tenant_id, vendor, upload \\ nil) do
    case approved_account(tenant_id, vendor) || transaction_account(tenant_id, upload) ||
           vendor_account(tenant_id, vendor) || slot_account(tenant_id, "expense") do
      nil -> {:error, :no_expense_account}
      account_id -> {:ok, account_id}
    end
  end

  @doc "The expense account of the bank transaction linked to `upload`, or nil."
  @spec transaction_account(String.t(), map() | nil) :: String.t() | nil
  def transaction_account(tenant_id, upload) do
    with id when is_binary(id) <- QontoMatch.bank_transaction_id(upload),
         account_id when is_binary(account_id) <-
           Repo.one(
             from(t in BankTransaction,
               where: t.tenant_id == ^tenant_id and t.id == ^id,
               select: t.expense_account_id
             )
           ),
         true <- active_account?(tenant_id, account_id) do
      account_id
    else
      _unknown -> nil
    end
  end

  @doc "The line account of the vendor's latest approved bill, or nil."
  @spec approved_account(String.t(), map() | nil) :: String.t() | nil
  def approved_account(tenant_id, vendor),
    do:
      vendor_account(
        tenant_id,
        vendor,
        from(bill in VendorBill, where: bill.approval_status == :approved)
      )

  defp vendor_account(tenant_id, vendor, bills \\ VendorBill)
  defp vendor_account(_tenant_id, nil, _bills), do: nil

  defp vendor_account(tenant_id, vendor, bills) do
    account_id =
      from(bill in bills,
        join: version in CanonicalVersion,
        on: version.document_id == bill.id and version.latest == true,
        where: bill.tenant_id == ^tenant_id and bill.vendor_id == ^vendor.id,
        order_by: [desc: coalesce(bill.approved_at, bill.inserted_at), desc: bill.id],
        limit: 1,
        select: fragment("?->'lines'->0->>'account_id'", version.payload)
      )
      |> Repo.one()

    if is_binary(account_id) and active_account?(tenant_id, account_id), do: account_id
  end

  @doc "The VAT allocation of the vendor's latest bill, else `shared`."
  @spec vat_allocation(String.t(), map() | nil) :: String.t()
  def vat_allocation(_tenant_id, nil), do: "shared"

  def vat_allocation(tenant_id, vendor) do
    from(bill in VendorBill,
      where: bill.tenant_id == ^tenant_id and bill.vendor_id == ^vendor.id,
      order_by: [desc: coalesce(bill.approved_at, bill.inserted_at), desc: bill.id],
      limit: 1,
      select: fragment("?->>'vat_allocation'", bill.metadata)
    )
    |> Repo.one()
    |> case do
      allocation when allocation in ~w(taxed exempt shared) -> allocation
      _none -> "shared"
    end
  end

  defp active_account?(tenant_id, account_id) do
    match?({:ok, _uuid}, Ecto.UUID.cast(account_id)) and
      Repo.exists?(
        from(account in Account,
          where:
            account.tenant_id == ^tenant_id and account.id == ^account_id and
              account.active == true
        )
      )
  end

  defp slot_account(tenant_id, slot) do
    from(account in Account,
      where: account.tenant_id == ^tenant_id and account.slot == ^slot and account.active == true,
      limit: 1,
      select: account.id
    )
    |> Repo.one()
  end

  @doc """
  Bills of the same vendor, currency and total dated within #{@match_window_days} days of the
  payload, at most two: two already make the purchase ambiguous.
  """
  @spec matches(String.t(), map() | nil, map()) :: [VendorBill.t()]
  def matches(_tenant_id, nil, _payload), do: []

  def matches(tenant_id, vendor, payload) do
    with {:ok, date} <- date(payload["bill_date"]),
         {:ok, total} <- decimal(payload["total_amount"]) do
      from(bill in VendorBill,
        as: :bill,
        where:
          bill.tenant_id == ^tenant_id and bill.vendor_id == ^vendor.id and
            bill.currency == ^payload["currency"] and bill.total_amount == ^total and
            bill.bill_date >= ^Date.add(date, -@match_window_days) and
            bill.bill_date <= ^Date.add(date, @match_window_days) and
            bill.approval_status != :void,
        where:
          not exists(
            from(version in CanonicalVersion,
              where:
                version.document_id == parent_as(:bill).id and version.latest == true and
                  fragment("(?->>'tombstone')::boolean IS TRUE", version.payload)
            )
          ),
        order_by: bill.id,
        limit: 2,
        lock: "FOR UPDATE"
      )
      |> Repo.all()
    else
      _unreadable -> []
    end
  end

  @doc "The proof of an existing bill; bills from before the marker were invoices."
  @spec bill_proof(VendorBill.t()) :: String.t()
  def bill_proof(%VendorBill{metadata: %{"proof" => proof}}) when is_binary(proof), do: proof
  def bill_proof(_bill), do: "invoice"

  defp date(value) when is_binary(value), do: Date.from_iso8601(value)
  defp date(_value), do: :error

  defp decimal(value) when is_binary(value) do
    case Decimal.parse(value) do
      {decimal, ""} -> {:ok, decimal}
      _invalid -> :error
    end
  end

  defp decimal(_value), do: :error
end
