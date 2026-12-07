# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Ledger.Changes.DualWriteSingleCurrency do
  @moduledoc "Dual-writes legacy manual journal input for a single-currency tenant."
  use Ash.Resource.Change

  alias Ash.Changeset
  alias Backfill.Domains.Platform

  @impl true
  def change(changeset, _opts, _context) do
    tenant_id = Changeset.get_attribute(changeset, :tenant_id)
    schema_version = Changeset.get_attribute(changeset, :currency_schema_version)

    case {tenant_id, schema_version} do
      {nil, _schema_version} -> changeset
      {_tenant_id, schema_version} when not is_nil(schema_version) -> changeset
      {tenant_id, nil} -> dual_write(changeset, tenant_id)
    end
  end

  defp dual_write(changeset, tenant_id) do
    functional_currency =
      Platform.get_tenant!(tenant_id, authorize?: false, tenant: tenant_id).functional_currency

    transaction_currency =
      Changeset.get_attribute(changeset, :primary_transaction_currency) ||
        Changeset.get_attribute(changeset, :currency) || functional_currency

    if transaction_currency == functional_currency do
      emit_default_telemetry(changeset, tenant_id, functional_currency)

      rate_date =
        Changeset.get_attribute(changeset, :effective_date) ||
          Changeset.get_attribute(changeset, :document_date) ||
          Changeset.get_attribute(changeset, :entry_date)

      lines =
        (Changeset.get_argument(changeset, :lines) || [])
        |> Enum.map(&dual_write_line(&1, functional_currency, rate_date))

      changeset
      |> Changeset.force_change_attribute(:currency, functional_currency)
      |> Changeset.force_change_attribute(:functional_currency, functional_currency)
      |> Changeset.force_change_attribute(:primary_transaction_currency, functional_currency)
      |> Changeset.force_change_attribute(:rate_date, rate_date)
      |> Changeset.force_change_attribute(:rate_provenance, %{
        lookup_method: :not_required,
        source: "not_required"
      })
      |> Changeset.force_change_attribute(:currency_schema_version, 1)
      |> Changeset.force_change_attribute(:currency_conversion_status, :not_required)
      |> Changeset.force_set_argument(:lines, lines)
    else
      changeset
    end
  end

  defp emit_default_telemetry(changeset, tenant_id, functional_currency) do
    if is_nil(Changeset.get_attribute(changeset, :currency)) do
      Backfill.Telemetry.currency_event(:compatibility_default_used, %{
        tenant_id: tenant_id,
        resource: "journal_entry",
        currency: functional_currency
      })
    end
  end

  defp dual_write_line(line, currency, rate_date) do
    debit =
      Map.get(line, :transaction_debit_amount) || Map.get(line, "transaction_debit_amount") ||
        Map.get(line, :debit_amount) || Map.get(line, "debit_amount")

    credit =
      Map.get(line, :transaction_credit_amount) || Map.get(line, "transaction_credit_amount") ||
        Map.get(line, :credit_amount) || Map.get(line, "credit_amount")

    Map.merge(line, %{
      transaction_currency: currency,
      transaction_debit_amount: debit,
      transaction_credit_amount: credit,
      functional_currency: currency,
      functional_debit_amount: debit,
      functional_credit_amount: credit,
      exchange_rate: Decimal.new(1),
      exchange_rate_date: rate_date,
      exchange_rate_source: "not_required",
      exchange_rate_metadata: %{lookup_method: :not_required},
      valuation_basis:
        Map.get(line, :valuation_basis) || Map.get(line, "valuation_basis") || :current
    })
  end
end
