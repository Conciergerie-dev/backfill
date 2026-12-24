# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Policies.PackHelpers do
  @moduledoc """
  Shared helper functions used across all Policy Pack modules.

  Import this module in pack files to avoid duplicating common functions
  for decimal conversion, balance validation, canonical validation,
  account map validation, and amount extraction.
  """

  alias Backfill.Connectors.Shared.LineNormalization
  alias Backfill.Policies.Error.{BalanceError, ConfigError, ValidationError}
  alias Backfill.Resources.Finance.Vendor
  alias Decimal, as: D

  # ── Decimal conversion ──────────────────────────────────────────────

  def to_decimal!(value, field_name) when is_binary(value) do
    case D.parse(value) do
      {d, _} ->
        d

      _ ->
        raise ValidationError,
          message: "Invalid decimal format for #{field_name}: #{inspect(value)}"
    end
  end

  def to_decimal!(%Decimal{} = value, _), do: value

  def to_decimal!(value, _field_name) when is_number(value) do
    D.from_float(value)
  end

  def to_decimal!(value, field_name),
    do:
      raise(ValidationError,
        message: "Invalid decimal value for #{field_name}: #{inspect(value)}"
      )

  # ── Balance validation ──────────────────────────────────────────────

  def declare_valuation_basis(lines, basis \\ :current) do
    Enum.map(lines, &Map.put_new(&1, :valuation_basis, basis))
  end

  def declare_valuation_with_residual(lines, canonical_version, config, basis \\ :current) do
    valued_lines = declare_valuation_basis(lines, basis)
    functional_currency = Map.get(config, :functional_currency)

    if is_binary(functional_currency) and canonical_version.currency != functional_currency and
         not Enum.any?(valued_lines, &(Map.get(&1, :valuation_basis) == :functional_residual)) do
      account_map = validate_account_map(config)

      {:ok, account_map} =
        validate_required_slots(account_map, ["realized_fx_gain", "realized_fx_loss"])

      line_number =
        valued_lines
        |> Enum.map(&Map.get(&1, :line_number, 0))
        |> Enum.max(fn -> 0 end)
        |> Kernel.+(1)

      dimensions = Map.get(List.first(valued_lines) || %{}, :dimensions, %{})

      residual = %{
        account_id: get_in(account_map, ["realized_fx_gain", :id]),
        source_version_id: canonical_version.id,
        source_line_id: nil,
        dimensions: dimensions,
        memo: "Currency Conversion Rounding",
        line_number: line_number,
        valuation_basis: :functional_residual,
        metadata: %{
          residual_type: :currency_conversion_rounding,
          functional_residual_accounts: %{
            debit: get_in(account_map, ["realized_fx_loss", :id]),
            credit: get_in(account_map, ["realized_fx_gain", :id])
          }
        }
      }

      valued_lines ++ [residual]
    else
      valued_lines
    end
  end

  def validate_balance(lines) do
    debits =
      lines
      |> Enum.map(fn line -> line.debit_amount || D.new("0") end)
      |> Enum.reduce(D.new("0"), &D.add/2)
      |> D.round(2)

    credits =
      lines
      |> Enum.map(fn line -> line.credit_amount || D.new("0") end)
      |> Enum.reduce(D.new("0"), &D.add/2)
      |> D.round(2)

    if D.equal?(debits, credits) do
      :ok
    else
      raise BalanceError,
        message: "Debits (#{D.to_string(debits)}) != Credits (#{D.to_string(credits)})",
        context: %{
          debits: D.to_string(debits),
          credits: D.to_string(credits),
          line_count: length(lines)
        }
    end
  end

  # ── Canonical validation (standard: total_amount + currency) ───────

  def validate_canonical(%{total_amount: total, currency: currency})
      when not is_nil(total) and not is_nil(currency) do
    :ok
  end

  def validate_canonical(canonical_version) do
    missing_fields =
      [:total_amount, :currency]
      |> Enum.filter(fn field ->
        is_nil(Map.get(canonical_version, field))
      end)

    raise ValidationError,
      message: "Missing required fields: #{inspect(missing_fields)}",
      context: %{
        missing_fields: missing_fields,
        canonical_version: Map.take(canonical_version, [:id, :total_amount, :currency])
      }
  end

  # ── Vendor name ────────────────────────────────────────────────────

  @doc "Fork: documents entered in Backfill keep the vendor's id, not its name."
  def vendor_name(canonical_version),
    do: known_vendor_name(canonical_version) || "Unknown Vendor"

  @doc "Fork: the vendor's name, or nil when the document has none."
  def known_vendor_name(%{payload: payload} = canonical_version) do
    get_in(payload, ["vendor", "name"]) || payload["vendor_name"] ||
      stored_vendor_name(Map.get(canonical_version, :tenant_id), payload["vendor_id"])
  end

  defp stored_vendor_name(tenant_id, vendor_id) when is_binary(tenant_id) do
    with {:ok, id} <- Ecto.UUID.cast(vendor_id),
         {:ok, %{name: name}} <-
           Ash.get(Vendor, id, tenant: tenant_id, authorize?: false, not_found_error?: false) do
      name
    else
      _missing -> nil
    end
  end

  defp stored_vendor_name(_tenant_id, _vendor_id), do: nil

  # ── Entry date resolution ──────────────────────────────────────────

  def entry_date(canonical_version) do
    case canonical_version do
      %{document_date: date} when not is_nil(date) ->
        date

      %{recorded_at: dt} when not is_nil(dt) ->
        DateTime.to_date(dt)

      _ ->
        raise ValidationError,
          message: "Missing required accounting date",
          context: %{
            missing_fields: [:document_date, :recorded_at],
            canonical_version: Map.take(canonical_version, [:id, :document_date, :recorded_at])
          }
    end
  end

  # ── Amount extraction variants ─────────────────────────────────────

  # get_total_amount: total_amount → payload total_amount → payload amount → 0
  # Used by: Invoice, SalesReceipt, CreditMemo, VendorBill, VendorCredit
  def get_total_amount(%{total_amount: amount}) when not is_nil(amount) do
    to_decimal!(amount, "total_amount")
  end

  def get_total_amount(%{payload: %{"total_amount" => amount}}) when not is_nil(amount) do
    to_decimal!(amount, "total_amount")
  end

  def get_total_amount(_), do: D.new("0")

  # get_total_amount_with_fallback: total_amount → payload total_amount → payload amount → 0
  # Used by: Payout, PayoutReversal, StripeFee, Transfer, BillPayment,
  #          RefundReceipt, Dispute, Payment, Adjustment
  def get_total_amount_with_fallback(%{total_amount: amount}) when not is_nil(amount) do
    to_decimal!(amount, "total_amount")
  end

  def get_total_amount_with_fallback(%{payload: %{"total_amount" => amount}})
      when not is_nil(amount) do
    to_decimal!(amount, "total_amount")
  end

  def get_total_amount_with_fallback(%{payload: %{"amount" => amount}})
      when not is_nil(amount) do
    to_decimal!(amount, "amount")
  end

  def get_total_amount_with_fallback(_), do: D.new("0")

  # get_amount_only: total_amount → payload amount → 0
  # Used by: BankTransfer, Expense, Income
  def get_amount_only(%{total_amount: amount}) when not is_nil(amount) do
    to_decimal!(amount, "total_amount")
  end

  def get_amount_only(%{payload: %{"amount" => amount}}) when not is_nil(amount) do
    to_decimal!(amount, "amount")
  end

  def get_amount_only(_), do: D.new("0")

  # get_absolute_amount: like get_total_amount_with_fallback but |abs|
  # Used by: BankTransaction
  def get_absolute_amount(%{total_amount: amount}) when not is_nil(amount) do
    to_decimal!(amount, "total_amount") |> D.abs()
  end

  def get_absolute_amount(%{payload: %{"total_amount" => amount}}) when not is_nil(amount) do
    to_decimal!(amount, "total_amount") |> D.abs()
  end

  def get_absolute_amount(%{payload: %{"amount" => amount}}) when not is_nil(amount) do
    to_decimal!(amount, "amount") |> D.abs()
  end

  def get_absolute_amount(_), do: D.new("0")

  # ── Account map validation ─────────────────────────────────────────

  def validate_account_map(%{account_map: map}) when is_map(map), do: map

  def validate_account_map(_) do
    raise ConfigError,
      message: "Invalid config: missing account_map. Configure slot assignments in Settings.",
      context: %{}
  end

  def validate_required_slots(map, required) do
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
          "Missing required slot assignments: #{inspect(missing)}. Assign accounts to these slots in Settings.",
        context: %{missing: missing, available: Map.keys(map)}
    end
  end

  # ── Line helpers ───────────────────────────────────────────────────

  # get_line_amount: line amount from atom or string key
  # Used by: Invoice, SalesReceipt, CreditMemo, VendorBill, VendorCredit
  def get_line_amount(%{amount: amount}) when not is_nil(amount),
    do: to_decimal!(amount, "line amount")

  def get_line_amount(%{"amount" => amount}) when not is_nil(amount),
    do: to_decimal!(amount, "line amount")

  def get_line_amount(_), do: D.new("0")

  # get_all_lines: lines from struct or payload
  # Used by: Invoice, SalesReceipt, CreditMemo
  def get_all_lines(canonical_version) do
    struct_lines = Map.get(canonical_version, :lines)

    case struct_lines do
      lines when is_list(lines) and lines != [] ->
        lines

      _ ->
        # Fall back to payload lines
        get_in(canonical_version.payload, ["lines"]) || []
    end
  end

  # get_line_field: handles both atom and string keys
  # Used by: Invoice, SalesReceipt, CreditMemo
  def get_line_field(line, field) when is_atom(field) do
    Map.get(line, field) || Map.get(line, to_string(field))
  end

  # ── Post-resolution nil check ──────────────────────────────────────

  # Used by: Invoice, SalesReceipt, VendorBill
  def validate_resolved_accounts(lines) do
    nil_lines = Enum.filter(lines, fn line -> is_nil(line.account_id) end)

    unless Enum.empty?(nil_lines) do
      memos = Enum.map_join(nil_lines, ", ", & &1.memo)

      raise ConfigError,
        message:
          "Could not resolve account for journal line(s): #{memos}. " <>
            "Set an account_id on the line, assign a product with an account, or configure the slot in Settings.",
        context: %{unresolved_lines: length(nil_lines)}
    end
  end

  # ── Payload tax/discount helpers (Invoice, SalesReceipt) ───────────

  def get_payload_tax(canonical_version) do
    tax = get_in(canonical_version.payload, ["tax_amount"])

    case tax do
      nil -> nil
      %Decimal{} = d -> if Decimal.gt?(d, D.new(0)), do: d, else: nil
      val when is_binary(val) -> parse_positive_decimal(val)
      val when is_number(val) and val > 0 -> D.from_float(val)
      _ -> nil
    end
  end

  def tax_slot_required?(canonical_version) do
    line_tax? =
      canonical_version
      |> get_all_lines()
      |> LineNormalization.filter_by_type("tax")
      |> Enum.any?(fn line ->
        line
        |> get_line_amount()
        |> zero_decimal?()
        |> Kernel.not()
      end)

    line_tax? or not is_nil(get_payload_tax(canonical_version))
  end

  def tax_line_metadata(canonical_version, line \\ %{}) do
    line_metadata = get_line_field(line, :metadata) || %{}
    provider_metadata = map_value(line_metadata, :metadata) || %{}

    tax_details =
      [
        get_line_field(line, :tax_details),
        map_value(line_metadata, :tax_details),
        map_value(provider_metadata, :tax_details),
        get_in(canonical_version.payload || %{}, ["tax_details"])
      ]
      |> Enum.find_value(&normalize_tax_details/1) || []

    detail = Enum.find(tax_details, &is_map/1) || %{}

    %{}
    |> put_present(
      "tax_code",
      first_present([
        get_line_field(line, :tax_code),
        map_value(line_metadata, :tax_code),
        map_value(line_metadata, "taxCode"),
        map_value(provider_metadata, :tax_code),
        map_value(provider_metadata, "taxCode"),
        map_value(detail, :tax_code),
        map_value(detail, "taxCode")
      ])
    )
    |> put_present(
      "jurisdiction",
      first_present([
        get_line_field(line, :jurisdiction),
        map_value(line_metadata, :jurisdiction),
        map_value(line_metadata, "jurisdictionName"),
        map_value(line_metadata, :jurisdiction_name),
        map_value(line_metadata, :jurisdiction_code),
        map_value(provider_metadata, :jurisdiction),
        map_value(provider_metadata, "jurisdictionName"),
        map_value(provider_metadata, :jurisdiction_name),
        map_value(provider_metadata, :jurisdiction_code),
        map_value(detail, :jurisdiction),
        map_value(detail, "jurisdictionName"),
        map_value(detail, :jurisdiction_name),
        map_value(detail, :jurisdiction_code)
      ])
    )
    |> put_present(
      "agency",
      first_present([
        get_line_field(line, :agency),
        map_value(line_metadata, :agency),
        map_value(line_metadata, "agencyName"),
        map_value(line_metadata, :agency_name),
        map_value(line_metadata, :tax_name),
        map_value(provider_metadata, :agency),
        map_value(provider_metadata, "agencyName"),
        map_value(provider_metadata, :agency_name),
        map_value(provider_metadata, :tax_name),
        map_value(detail, :agency),
        map_value(detail, "agencyName"),
        map_value(detail, :agency_name),
        map_value(detail, :tax_name)
      ])
    )
    |> put_present(
      "provider",
      first_present([
        map_value(line_metadata, :provider),
        map_value(provider_metadata, :provider),
        map_value(detail, :provider_key),
        map_value(detail, "providerKey")
      ])
    )
    |> put_present(
      "taxable_amount",
      [
        get_line_field(line, :taxable_amount),
        map_value(line, "taxableAmount"),
        map_value(line_metadata, :taxable_amount),
        map_value(line_metadata, "taxableAmount"),
        map_value(provider_metadata, :taxable_amount),
        map_value(provider_metadata, "taxableAmount"),
        map_value(detail, :taxable_amount),
        map_value(detail, "taxableAmount")
      ]
      |> first_present()
      |> metadata_decimal()
    )
    |> put_present(
      "tax_exempt_reason",
      first_present([
        get_line_field(line, :tax_exempt_reason),
        map_value(line_metadata, :tax_exempt_reason),
        map_value(line_metadata, "taxExemptReason"),
        map_value(provider_metadata, :tax_exempt_reason),
        map_value(provider_metadata, "taxExemptReason"),
        map_value(provider_metadata, "exemptReason"),
        map_value(detail, :tax_exempt_reason),
        map_value(detail, "taxExemptReason")
      ])
    )
    |> put_present("tax_details", tax_details)
  end

  def get_payload_discount(canonical_version) do
    discount = get_in(canonical_version.payload, ["discount_amount"])

    case discount do
      nil -> nil
      %Decimal{} = d -> if Decimal.gt?(d, D.new(0)), do: d, else: nil
      val when is_binary(val) -> parse_positive_decimal(val)
      val when is_number(val) and val > 0 -> D.from_float(val)
      _ -> nil
    end
  end

  def parse_positive_decimal(val) do
    case D.parse(val) do
      {d, _} -> if Decimal.gt?(d, D.new(0)), do: d, else: nil
      :error -> nil
    end
  end

  def zero_decimal?(%Decimal{} = d), do: Decimal.eq?(d, D.new(0))
  def zero_decimal?(_), do: false

  defp normalize_tax_details(details) when is_list(details) and details != [], do: details
  defp normalize_tax_details(%{} = detail) when map_size(detail) > 0, do: [detail]
  defp normalize_tax_details(_), do: nil

  defp first_present(values) do
    Enum.find(values, &present?/1)
  end

  defp present?(value) when is_binary(value), do: String.trim(value) != ""
  defp present?(value) when is_list(value), do: value != []
  defp present?(nil), do: false
  defp present?(_), do: true

  defp put_present(map, _key, nil), do: map
  defp put_present(map, _key, ""), do: map
  defp put_present(map, _key, []), do: map
  defp put_present(map, key, value), do: Map.put(map, key, value)

  defp map_value(map, key) when is_map(map) and is_atom(key) do
    Map.get(map, key) || Map.get(map, Atom.to_string(key))
  end

  defp map_value(map, key) when is_map(map), do: Map.get(map, key)
  defp map_value(_, _), do: nil

  defp metadata_decimal(nil), do: nil
  defp metadata_decimal(%Decimal{} = value), do: Decimal.to_string(value, :normal)

  defp metadata_decimal(value) when is_integer(value),
    do: value |> D.new() |> Decimal.to_string(:normal)

  defp metadata_decimal(value) when is_float(value),
    do: value |> D.from_float() |> Decimal.to_string(:normal)

  defp metadata_decimal(value) when is_binary(value) do
    case D.parse(value) do
      {decimal, ""} -> Decimal.to_string(decimal, :normal)
      _ -> nil
    end
  end

  defp metadata_decimal(_), do: nil

  # ── Date parsing (Expense, Deposit) ────────────────────────────────

  def parse_date(%Date{} = date), do: date

  def parse_date(str) when is_binary(str) do
    case Date.from_iso8601(str) do
      {:ok, date} -> date
      _ -> nil
    end
  end

  def parse_date(_), do: nil
end
