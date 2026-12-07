# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.SettlementValidation do
  @moduledoc "Shared invariants for locked receivable and payable settlement projections."

  import Ecto.Query

  alias Ash.Changeset
  alias Backfill.Finance.SettlementAllocation
  alias Backfill.Money.Currency
  alias Backfill.Repo
  alias Backfill.Resources.{DocumentEdge, Tenant}

  @errors %{
    payment: %{
      currency: :payment_allocation_currency_mismatch,
      amount: :payment_allocation_amount_mismatch,
      valuation: :payment_allocation_valuation_unsupported,
      projection: :payment_invoice_settlement_projection_unreconciled
    },
    bill_payment: %{
      currency: :bill_payment_allocation_currency_mismatch,
      amount: :bill_payment_allocation_amount_mismatch,
      valuation: :bill_payment_allocation_valuation_unsupported,
      projection: :bill_payment_vendor_bill_settlement_projection_unreconciled
    }
  }

  @doc "Validates units before applying numeric allocations to locked documents."
  def allocation_units(_kind, _tenant_id, _payload, desired, _documents)
      when map_size(desired) == 0,
      do: :ok

  def allocation_units(kind, tenant_id, payload, desired, documents) do
    functional_currency =
      Repo.one!(from(t in Tenant, where: t.id == ^tenant_id, select: t.functional_currency))

    payment_currency = Currency.normalize_code(payload["currency"])
    errors = Map.fetch!(@errors, kind)

    Enum.reduce_while(desired, :ok, fn {document_id, requested}, :ok ->
      document = Map.fetch!(documents, document_id)
      allocation = requested.allocation
      amounts = [allocation["document_amount"], allocation["settlement_amount"]]

      cond do
        not currencies_match?(payment_currency, payload, document, allocation) ->
          {:halt, {:error, errors.currency}}

        not Enum.all?(amounts, &amount_matches?(&1, requested.amount)) ->
          {:halt, {:error, errors.amount}}

        payment_currency != Currency.normalize_code(functional_currency) or
            SettlementAllocation.snapshot?(allocation) ->
          {:halt, {:error, errors.valuation}}

        true ->
          {:cont, :ok}
      end
    end)
  end

  @doc "Refuses to overwrite imported or otherwise unreconciled paid amounts."
  def paid_projection(_kind, _document, _recorded_paid, :none), do: :ok

  def paid_projection(kind, document, recorded_paid, _change) do
    if Decimal.eq?(document.amount_paid || Decimal.new(0), recorded_paid),
      do: :ok,
      else: {:error, Map.fetch!(@errors, kind).projection}
  end

  @doc "Checks removal against current paid state and all incoming settlement edges."
  def removable(document, error) do
    active_settlement? =
      DocumentEdge
      |> where(
        [edge],
        edge.tenant_id == ^document.tenant_id and edge.target_document_id == ^document.id and
          edge.edge_type == :settles and
          fragment("COALESCE(?->>'application_status', 'active') != 'withdrawn'", edge.metadata)
      )
      |> Repo.exists?()

    if Decimal.positive?(document.amount_paid || Decimal.new(0)) or
         document.payment_status in [:paid, :partially_paid] or active_settlement?,
       do: {:error, error},
       else: :ok
  end

  @doc "Allows old settlements on voided documents to be withdrawn, but never increased."
  def balance_change(%{approval_status: :void} = document, amount_paid, error) do
    with {:ok, amount} <- Decimal.cast(amount_paid),
         true <- Decimal.compare(amount, document.amount_paid || Decimal.new(0)) in [:lt, :eq] do
      :ok
    else
      _invalid_or_increased -> {:error, error}
    end
  end

  def balance_change(_document, _amount_paid, _error), do: :ok

  @doc "Applies the same settlement guard to replacement payloads that void or change currency."
  def replacement(document, payload, error) do
    status = payload["approval_status"] || payload["status"]
    currency = payload["currency"] || document.currency

    if (status in [:void, "void"] and document.approval_status != :void) or
         Currency.normalize_code(currency) != Currency.normalize_code(document.currency),
       do: removable(document, error),
       else: :ok
  end

  @doc "Preserves the live paid projection when editing a document header."
  def preserve_projection(changeset, document, remaining_field, error) do
    total = Changeset.get_attribute(changeset, :total_amount) || Decimal.new(0)
    paid = document.amount_paid || Decimal.new(0)
    remaining = Decimal.sub(total, paid)

    if Decimal.negative?(remaining) do
      {:error, error}
    else
      status =
        cond do
          Decimal.equal?(remaining, 0) -> :paid
          Decimal.positive?(paid) -> :partially_paid
          document.payment_status in [:paid, :uncollectible] -> document.payment_status
          true -> :unpaid
        end

      {:ok,
       changeset
       |> Changeset.force_change_attribute(:amount_paid, paid)
       |> Changeset.force_change_attribute(remaining_field, remaining)
       |> Changeset.force_change_attribute(:payment_status, status)}
    end
  end

  @doc "Takes the row before authenticating a head, without waiting behind a settlement's locator lock."
  def lock_existing_target(resource, tenant_id, opts, error_reason) do
    # Document writers hold the locator first; settlement companions hold rows
    # first. NOWAIT prevents an inverted row/locator wait from deadlocking.
    if Keyword.get(opts, :provenance_document_exists?, false) do
      locator = Keyword.fetch!(opts, :provenance_target_locator)

      query =
        from(document in resource,
          where:
            document.tenant_id == ^tenant_id and
              document.source_system == ^locator["source_system"] and
              document.source_id == ^locator["source_id"]
        )

      query =
        case locator["connection_id"] do
          nil -> where(query, [document], is_nil(document.connection_id))
          connection_id -> where(query, [document], document.connection_id == ^connection_id)
        end

      query |> lock("FOR UPDATE NOWAIT") |> Repo.one!()
    end

    :ok
  rescue
    error in Postgrex.Error ->
      if error.postgres[:code] == :lock_not_available,
        do: {:error, error_reason},
        else: reraise(error, __STACKTRACE__)
  end

  defp currencies_match?(payment_currency, payload, document, allocation) do
    currencies = [
      document.currency,
      payload["source_currency"] || payload["currency"],
      payload["settlement_currency"] || payload["currency"],
      allocation["document_currency"] || payload["currency"],
      allocation["settlement_currency"] || payload["currency"]
    ]

    match?({:ok, _}, payment_currency) and
      Enum.all?(currencies, &(Currency.normalize_code(&1) == payment_currency))
  end

  defp amount_matches?(nil, _amount), do: true

  defp amount_matches?(value, amount) do
    case Decimal.cast(value) do
      {:ok, value} -> Decimal.eq?(value, amount)
      :error -> false
    end
  end
end
