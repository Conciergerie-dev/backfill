# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Policies.BankTransactionPack do
  @moduledoc """
  Policy Pack to transform bank transactions into journal entries.

  Handles various bank transaction types from bank feeds (Chase, Amex, etc.):

  ## Transaction Types

  - `deposit` - Money coming into bank account
    - Debit: bank
    - Credit: revenue (or specified income account)

  - `expense` - Money going out of bank account
    - Debit: expense
    - Credit: bank

  - `transfer_in` - Transfer from another account
    - Debit: bank
    - Credit: source bank/credit_card

  - `transfer_out` - Transfer to another account
    - Debit: destination bank/credit_card
    - Credit: bank

  - `bank_fee` - Bank service fees
    - Debit: expense (bank fees)
    - Credit: bank

  - `refund` - Refund received
    - Debit: bank
    - Credit: expense (refund_expense)

  - `credit_card_charge` - Credit card purchase (for credit card feeds)
    - Debit: expense
    - Credit: credit_card

  - `credit_card_credit` - Credit card refund/credit from vendor
    - Debit: credit_card (reduces liability)
    - Credit: expense (reduces expense)

  - `credit_card_payment` - Payment to credit card (appears on bank feed)
    - Debit: credit_card
    - Credit: bank

  ## Account Slots Required

  Depending on transaction type, requires:
  - `bank` - Primary bank account (checking)
  - `credit_card` - Credit card liability account
  - `expense` - Default expense account
  - `revenue` - Default revenue account

  ## Payload Structure

  The canonical version payload should include:
  - `transaction_type` - One of the types above
  - `amount` - Transaction amount (always positive)
  - `description` - Transaction description/memo
  - `merchant` - Merchant name (if available)
  - `category` - Category from bank (if available)
  - `expense_account` - Override expense account code (optional)
  - `transfer_account` - For transfers, the other account's slot (optional)
  """

  @behaviour Backfill.Policies.Registry

  import Backfill.Policies.PackHelpers, except: [validate_canonical: 1]

  alias Backfill.Policies.DimensionExtractor
  alias Backfill.Policies.Error.{ConfigError, ValidationError}
  alias Decimal, as: D

  @valid_transaction_types ~w(deposit expense transfer_in transfer_out bank_fee refund credit_card_charge credit_card_payment credit_card_credit)

  @impl true
  def execute(canonical_version, config) do
    with :ok <- validate_canonical(canonical_version),
         {:ok, account_map} <- resolve_account_codes(config, canonical_version),
         {:ok, entry_attrs} <- build_journal_entry(canonical_version),
         {:ok, lines} <- build_journal_lines(canonical_version, account_map),
         :ok <- validate_balance(lines) do
      {:ok, %{entry: entry_attrs, lines: declare_valuation_basis(lines)}}
    end
  end

  defp validate_canonical(canonical_version) do
    transaction_type = get_transaction_type(canonical_version)

    cond do
      is_nil(transaction_type) ->
        raise ValidationError,
          message: "Missing transaction_type in payload",
          context: %{canonical_version_id: canonical_version.id}

      transaction_type not in @valid_transaction_types ->
        raise ValidationError,
          message: "Invalid transaction_type: #{transaction_type}",
          context: %{
            valid_types: @valid_transaction_types,
            received: transaction_type
          }

      true ->
        :ok
    end
  end

  defp get_transaction_type(%{payload: %{"transaction_type" => type}}) when is_binary(type),
    do: type

  defp get_transaction_type(_), do: nil

  defp resolve_account_codes(config, canonical_version) do
    map = validate_account_map(config)
    transaction_type = get_transaction_type(canonical_version)
    required = required_accounts_for_type(transaction_type)

    # Override account_map with bank account's linked GL account if available
    map = apply_bank_account_override(map, canonical_version)

    missing =
      Enum.filter(required, fn slot ->
        case Map.get(map, slot) do
          %{id: id} when is_binary(id) -> false
          _ -> true
        end
      end)

    if Enum.empty?(missing) do
      {:ok, map}
    else
      raise ConfigError,
        message:
          "Missing required slot assignments for #{transaction_type}: #{inspect(missing)}. Assign accounts to these slots in Settings.",
        context: %{
          transaction_type: transaction_type,
          missing: missing,
          available: Map.keys(map)
        }
    end
  end

  # Override the account_map with the bank account's linked GL account
  # This allows each bank account to have its own GL account, with slots as fallback
  defp apply_bank_account_override(map, canonical_version) do
    payload = canonical_version.payload || %{}
    gl_account_id = payload["bank_account_gl_account_id"]
    bank_account_type = payload["bank_account_type"]

    if gl_account_id && gl_account_id != "" do
      # Determine which slot to override based on bank account type
      slot =
        case bank_account_type do
          "credit_card" -> "credit_card"
          _ -> "bank"
        end

      # Override the slot with the bank account's linked GL account
      Map.put(map, slot, %{id: gl_account_id, code: nil})
    else
      map
    end
  end

  defp required_accounts_for_type("deposit"), do: ["bank", "revenue"]
  defp required_accounts_for_type("expense"), do: ["bank", "expense"]
  defp required_accounts_for_type("transfer_in"), do: ["bank"]
  defp required_accounts_for_type("transfer_out"), do: ["bank"]
  defp required_accounts_for_type("bank_fee"), do: ["bank", "expense"]
  defp required_accounts_for_type("refund"), do: ["bank", "expense"]
  defp required_accounts_for_type("credit_card_charge"), do: ["credit_card", "expense"]
  defp required_accounts_for_type("credit_card_credit"), do: ["credit_card", "expense"]
  defp required_accounts_for_type("credit_card_payment"), do: ["bank", "credit_card"]
  defp required_accounts_for_type(_), do: ["bank", "expense"]

  defp build_journal_entry(canonical_version) do
    je_entry_date = entry_date(canonical_version)

    description = get_description(canonical_version)
    transaction_type = get_transaction_type(canonical_version)

    {:ok,
     %{
       entry_date: je_entry_date,
       memo: "#{humanize_type(transaction_type)}: #{description}",
       status: :draft
     }}
  end

  defp get_description(canonical_version) do
    payload = canonical_version.payload || %{}

    payload["description"] ||
      payload["merchant"] ||
      payload["memo"] ||
      "Bank Transaction"
  end

  defp humanize_type("deposit"), do: "Deposit"
  defp humanize_type("expense"), do: "Expense"
  defp humanize_type("transfer_in"), do: "Transfer In"
  defp humanize_type("transfer_out"), do: "Transfer Out"
  defp humanize_type("bank_fee"), do: "Bank Fee"
  defp humanize_type("refund"), do: "Refund"
  defp humanize_type("credit_card_charge"), do: "Credit Card"
  defp humanize_type("credit_card_credit"), do: "CC Credit"
  defp humanize_type("credit_card_payment"), do: "CC Payment"
  defp humanize_type(type), do: type

  defp build_journal_lines(canonical_version, account_map) do
    transaction_type = get_transaction_type(canonical_version)
    amount = get_amount(canonical_version)
    dimensions = build_dimensions(canonical_version)

    lines =
      build_lines_for_type(transaction_type, canonical_version, account_map, amount, dimensions)

    {:ok, lines}
  end

  # Deposit: Debit bank, Credit revenue
  defp build_lines_for_type("deposit", canonical_version, account_map, amount, dimensions) do
    # Use revenue_account_id (UUID) from payload, fall back to revenue slot
    revenue_account_id =
      get_in(canonical_version.payload, ["revenue_account_id"]) ||
        get_in(account_map, ["revenue", :id])

    [
      %{
        account_id: get_in(account_map, ["bank", :id]),
        debit_amount: amount,
        credit_amount: nil,
        source_version_id: canonical_version.id,
        source_line_id: nil,
        dimensions: dimensions,
        memo: "Bank Deposit",
        line_number: 1
      },
      %{
        account_id: revenue_account_id,
        debit_amount: nil,
        credit_amount: amount,
        source_version_id: canonical_version.id,
        source_line_id: nil,
        dimensions: dimensions,
        memo: "Revenue",
        line_number: 2
      }
    ]
  end

  # Expense: Debit expense, Credit bank
  defp build_lines_for_type("expense", canonical_version, account_map, amount, dimensions) do
    # Use expense_account_id (UUID) from payload, fall back to expense slot
    expense_account_id =
      get_in(canonical_version.payload, ["expense_account_id"]) ||
        get_in(account_map, ["expense", :id])

    [
      %{
        account_id: expense_account_id,
        debit_amount: amount,
        credit_amount: nil,
        source_version_id: canonical_version.id,
        source_line_id: nil,
        dimensions: dimensions,
        memo: "Expense",
        line_number: 1
      },
      %{
        account_id: get_in(account_map, ["bank", :id]),
        debit_amount: nil,
        credit_amount: amount,
        source_version_id: canonical_version.id,
        source_line_id: nil,
        dimensions: dimensions,
        memo: "Bank Withdrawal",
        line_number: 2
      }
    ]
  end

  # Bank Fee: Debit expense (fees), Credit bank
  defp build_lines_for_type("bank_fee", canonical_version, account_map, amount, dimensions) do
    # Use expense_account_id (UUID) from payload for fees, fall back to expense slot
    fee_account_id =
      get_in(canonical_version.payload, ["expense_account_id"]) ||
        get_in(account_map, ["expense", :id])

    [
      %{
        account_id: fee_account_id,
        debit_amount: amount,
        credit_amount: nil,
        source_version_id: canonical_version.id,
        source_line_id: nil,
        dimensions: dimensions,
        memo: "Bank Fee",
        line_number: 1
      },
      %{
        account_id: get_in(account_map, ["bank", :id]),
        debit_amount: nil,
        credit_amount: amount,
        source_version_id: canonical_version.id,
        source_line_id: nil,
        dimensions: dimensions,
        memo: "Bank",
        line_number: 2
      }
    ]
  end

  # Refund: Debit bank, Credit expense
  defp build_lines_for_type("refund", canonical_version, account_map, amount, dimensions) do
    # Use expense_account_id (UUID) from payload, fall back to expense slot
    expense_account_id =
      get_in(canonical_version.payload, ["expense_account_id"]) ||
        get_in(account_map, ["expense", :id])

    [
      %{
        account_id: get_in(account_map, ["bank", :id]),
        debit_amount: amount,
        credit_amount: nil,
        source_version_id: canonical_version.id,
        source_line_id: nil,
        dimensions: dimensions,
        memo: "Refund Received",
        line_number: 1
      },
      %{
        account_id: expense_account_id,
        debit_amount: nil,
        credit_amount: amount,
        source_version_id: canonical_version.id,
        source_line_id: nil,
        dimensions: dimensions,
        memo: "Expense Refund",
        line_number: 2
      }
    ]
  end

  # Transfer In: Debit bank, Credit transfer source
  defp build_lines_for_type("transfer_in", canonical_version, account_map, amount, dimensions) do
    # Use transfer_account_id (UUID) from payload, fall back to bank slot
    transfer_account_id =
      get_in(canonical_version.payload, ["transfer_account_id"]) ||
        get_in(account_map, ["bank", :id])

    [
      %{
        account_id: get_in(account_map, ["bank", :id]),
        debit_amount: amount,
        credit_amount: nil,
        source_version_id: canonical_version.id,
        source_line_id: nil,
        dimensions: dimensions,
        memo: "Transfer In",
        line_number: 1
      },
      %{
        account_id: transfer_account_id,
        debit_amount: nil,
        credit_amount: amount,
        source_version_id: canonical_version.id,
        source_line_id: nil,
        dimensions: dimensions,
        memo: "Transfer From",
        line_number: 2
      }
    ]
  end

  # Transfer Out: Debit transfer destination, Credit bank
  defp build_lines_for_type("transfer_out", canonical_version, account_map, amount, dimensions) do
    # Use transfer_account_id (UUID) from payload, fall back to bank slot
    transfer_account_id =
      get_in(canonical_version.payload, ["transfer_account_id"]) ||
        get_in(account_map, ["bank", :id])

    [
      %{
        account_id: transfer_account_id,
        debit_amount: amount,
        credit_amount: nil,
        source_version_id: canonical_version.id,
        source_line_id: nil,
        dimensions: dimensions,
        memo: "Transfer To",
        line_number: 1
      },
      %{
        account_id: get_in(account_map, ["bank", :id]),
        debit_amount: nil,
        credit_amount: amount,
        source_version_id: canonical_version.id,
        source_line_id: nil,
        dimensions: dimensions,
        memo: "Transfer Out",
        line_number: 2
      }
    ]
  end

  # Credit Card Charge: Debit expense, Credit credit_card
  defp build_lines_for_type(
         "credit_card_charge",
         canonical_version,
         account_map,
         amount,
         dimensions
       ) do
    # Use expense_account_id (UUID) from payload, fall back to expense slot
    expense_account_id =
      get_in(canonical_version.payload, ["expense_account_id"]) ||
        get_in(account_map, ["expense", :id])

    [
      %{
        account_id: expense_account_id,
        debit_amount: amount,
        credit_amount: nil,
        source_version_id: canonical_version.id,
        source_line_id: nil,
        dimensions: dimensions,
        memo: "Credit Card Expense",
        line_number: 1
      },
      %{
        account_id: get_in(account_map, ["credit_card", :id]),
        debit_amount: nil,
        credit_amount: amount,
        source_version_id: canonical_version.id,
        source_line_id: nil,
        dimensions: dimensions,
        memo: "Credit Card",
        line_number: 2
      }
    ]
  end

  # Credit Card Credit: Debit credit_card (reduce liability), Credit expense (reduce expense)
  # This is the inverse of credit_card_charge — a vendor refund to a credit card.
  defp build_lines_for_type(
         "credit_card_credit",
         canonical_version,
         account_map,
         amount,
         dimensions
       ) do
    expense_account_id =
      get_in(canonical_version.payload, ["expense_account_id"]) ||
        get_in(account_map, ["expense", :id])

    [
      %{
        account_id: get_in(account_map, ["credit_card", :id]),
        debit_amount: amount,
        credit_amount: nil,
        source_version_id: canonical_version.id,
        source_line_id: nil,
        dimensions: dimensions,
        memo: "CC Credit",
        line_number: 1
      },
      %{
        account_id: expense_account_id,
        debit_amount: nil,
        credit_amount: amount,
        source_version_id: canonical_version.id,
        source_line_id: nil,
        dimensions: dimensions,
        memo: "Expense Refund",
        line_number: 2
      }
    ]
  end

  # Credit Card Payment: Debit credit_card, Credit bank (or transfer_account if specified)
  defp build_lines_for_type(
         "credit_card_payment",
         canonical_version,
         account_map,
         amount,
         dimensions
       ) do
    # Use transfer_account_id if specified (the bank account the payment came from)
    # This allows users to specify which checking account the payment came from
    bank_account_id =
      get_in(canonical_version.payload, ["transfer_account_id"]) ||
        get_in(account_map, ["bank", :id])

    [
      %{
        account_id: get_in(account_map, ["credit_card", :id]),
        debit_amount: amount,
        credit_amount: nil,
        source_version_id: canonical_version.id,
        source_line_id: nil,
        dimensions: dimensions,
        memo: "CC Payment",
        line_number: 1
      },
      %{
        account_id: bank_account_id,
        debit_amount: nil,
        credit_amount: amount,
        source_version_id: canonical_version.id,
        source_line_id: nil,
        dimensions: dimensions,
        memo: "Bank",
        line_number: 2
      }
    ]
  end

  # Fallback: treat as expense
  defp build_lines_for_type(_unknown_type, canonical_version, account_map, amount, dimensions) do
    build_lines_for_type("expense", canonical_version, account_map, amount, dimensions)
  end

  defp build_dimensions(canonical_version) do
    payload = canonical_version.payload || %{}

    additional =
      %{}
      |> maybe_add("merchant", payload["merchant"])
      |> maybe_add("category", payload["category"])
      |> maybe_add("bank_transaction_id", payload["external_id"])

    DimensionExtractor.build_header_line_dimensions(canonical_version, additional)
  end

  defp maybe_add(map, _key, nil), do: map
  defp maybe_add(map, key, value), do: Map.put(map, key, value)

  defp get_amount(%{total_amount: amount}) when not is_nil(amount) do
    to_decimal!(amount, "total_amount") |> D.abs()
  end

  defp get_amount(%{payload: %{"total_amount" => amount}}) when not is_nil(amount) do
    to_decimal!(amount, "total_amount") |> D.abs()
  end

  defp get_amount(%{payload: %{"amount" => amount}}) when not is_nil(amount) do
    to_decimal!(amount, "amount") |> D.abs()
  end

  defp get_amount(_), do: D.new("0")
end
