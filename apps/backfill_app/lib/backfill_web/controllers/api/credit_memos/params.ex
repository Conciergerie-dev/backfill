# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Api.CreditMemos.Params do
  @moduledoc false

  import Backfill.MapUtils, only: [maybe_put: 3]

  alias Backfill.Contracts.Canonical.CreditMemoStatus
  alias BackfillWeb.Api.ControllerHelpers, as: H

  @rest_create_fields ~w(
    subsidiary_id document_number customer_id applied_document_currency
    approval_status reason_code memo currency total_amount subtotal tax_amount discount_amount
    document_date effective_date issued_at applied_at refunded_at billing_address shipping_address
    billing_state billing_country_code lines dimensions metadata
  )
  @rest_update_fields ~w(
    subsidiary_id document_number customer_id applied_document_currency
    reason_code memo currency total_amount subtotal tax_amount discount_amount document_date
    effective_date issued_at applied_at refunded_at billing_address shipping_address billing_state
    billing_country_code lines dimensions metadata
  )
  @rest_authority_fields ~w(
    id memo_id tenant_id connection_id source_id source_system actor actor_id executor executor_id
    mutation_context mutation_event mutation_group_id mutation_id provenance base
    expected_base_version_id expected_base_content_hash target_document_id
  )
  @rest_application_fields ~w(amount_applied amount_remaining application_status)
  @rest_unclaimed_fx_fields ~w(
    exchange_rate exchange_rate_date exchange_rate_source exchange_rate_metadata
  )
  @rest_unclaimed_relationship_fields ~w(invoice_id)

  def normalize_create_payload(params, source_system) do
    params
    |> Map.put("source_system", source_system)
    |> Map.put_new("memo_id", Ash.UUID.generate())
  end

  @doc "Returns the bounded REST create business payload or rejects forged server authority."
  def normalize_rest_create_payload(params) when is_map(params) do
    with :ok <- reject_authority_fields(params),
         :ok <- reject_unclaimed_relationship_fields(params),
         :ok <- validate_create_status(params),
         :ok <- reject_create_application_projection(params),
         :ok <- reject_unclaimed_fx_fields(params),
         :ok <- validate_currency_pair(params["currency"], params["applied_document_currency"]) do
      {:ok, Map.take(params, @rest_create_fields)}
    end
  end

  @doc "Returns the bounded REST correction fields or rejects unsupported root application edits."
  def normalize_rest_update_params(record, params) when is_map(params) do
    with :ok <- reject_authority_fields(params),
         :ok <- reject_unclaimed_relationship_fields(params),
         :ok <- validate_update_approval_status(record, params),
         :ok <- reject_update_lifecycle_fields(params),
         :ok <- validate_application_projection(record, params),
         :ok <- validate_total_against_application(record, params),
         :ok <- reject_unclaimed_fx_fields(params),
         :ok <-
           validate_currency_pair(
             params["currency"] || Map.get(record, :currency),
             params["applied_document_currency"] ||
               Map.get(record, :applied_document_currency)
           ) do
      normalized =
        params
        |> Map.take(@rest_update_fields)
        |> maybe_put_approval_status(params["status"])

      {:ok, normalized}
    end
  end

  defp reject_update_lifecycle_fields(params) do
    status = params["status"]

    if Map.has_key?(params, "approval_status") or CreditMemoStatus.approval_filter?(status) do
      {:error,
       {:invalid_payload,
        %{
          approval_status:
            "must change through the submit, approve, reject, void, or delete lifecycle action"
        }}}
    else
      :ok
    end
  end

  def normalize_update_payload(record, latest_payload, params) do
    latest_payload
    |> H.put_payload_identity(record, "memo_id")
    |> H.put_payload_default("currency", record.currency)
    |> H.put_payload_default("total_amount", record.total_amount || Decimal.new("0"))
    |> H.put_payload_default("document_number", record.document_number)
    |> H.put_payload_default("customer_id", record.customer_id)
    |> H.put_payload_default("document_date", Map.get(record, :document_date))
    |> H.put_payload_default("effective_date", Map.get(record, :effective_date))
    |> H.put_payload_default("issued_at", Map.get(record, :issued_at))
    |> H.put_payload_default("lines", [])
    |> H.merge_string_attrs(normalize_update_params(params))
    |> maybe_put_status(params["status"])
  end

  def normalize_update_params(params) do
    status = params["status"]

    approval_status =
      params["approval_status"] || CreditMemoStatus.parse_approval_status(status)

    application_status =
      params["application_status"] || CreditMemoStatus.parse_application_status(status)

    %{}
    |> maybe_put(:approval_status, approval_status)
    |> maybe_put(:application_status, application_status)
    |> maybe_put(:document_number, params["document_number"])
    |> maybe_put(:customer_id, params["customer_id"])
    |> maybe_put(:currency, params["currency"])
    |> maybe_put(:total_amount, params["total_amount"])
    |> maybe_put(:issued_at, params["issued_at"])
    |> maybe_put(:metadata, params["metadata"])
  end

  defp reject_authority_fields(params) do
    case Enum.find(@rest_authority_fields, &Map.has_key?(params, &1)) do
      nil ->
        :ok

      field ->
        {:error,
         {:invalid_payload,
          %{field => "is server-owned and cannot be supplied by this authenticated route"}}}
    end
  end

  defp reject_create_application_projection(params) do
    if Enum.any?(@rest_application_fields, &Map.has_key?(params, &1)) do
      {:error,
       {:invalid_payload,
        %{
          application_status:
            "is derived as open on create; application edges are outside this route"
        }}}
    else
      :ok
    end
  end

  defp reject_unclaimed_relationship_fields(params) do
    case Enum.find(@rest_unclaimed_relationship_fields, &Map.has_key?(params, &1)) do
      nil ->
        :ok

      field ->
        {:error,
         {:invalid_payload,
          %{
            field =>
              "is not accepted because this route does not authenticate application-edge authority"
          }}}
    end
  end

  defp validate_create_status(%{"approval_status" => "void"}) do
    {:error,
     {:invalid_payload, %{approval_status: "cannot be void on create; use the lifecycle action"}}}
  end

  defp validate_create_status(%{"status" => "open"}), do: :ok

  defp validate_create_status(params) do
    message =
      if params["status"] in [nil, ""],
        do: "is required and must be open",
        else: "must be open; lifecycle and application state are server-owned"

    {:error, {:invalid_payload, %{status: message}}}
  end

  defp validate_update_approval_status(%{approval_status: :void}, _params) do
    {:error,
     {:invalid_payload,
      %{status: "void credit memos cannot be changed through the correction route"}}}
  end

  defp validate_update_approval_status(record, params) do
    supplied =
      params["approval_status"] ||
        CreditMemoStatus.parse_approval_status(params["status"])

    if supplied in [nil, ""] or to_string(supplied) == to_string(record.approval_status) do
      :ok
    else
      {:error,
       {:invalid_payload,
        %{approval_status: "cannot change through this route; use the lifecycle action"}}}
    end
  end

  defp reject_unclaimed_fx_fields(params) do
    case Enum.find(@rest_unclaimed_fx_fields, &Map.has_key?(params, &1)) do
      nil ->
        :ok

      field ->
        {:error,
         {:invalid_payload,
          %{
            field =>
              "is not accepted because this route does not authenticate exchange-rate authority"
          }}}
    end
  end

  defp validate_currency_pair(document_currency, applied_document_currency)
       when document_currency in [nil, ""] or applied_document_currency in [nil, ""] or
              document_currency == applied_document_currency,
       do: :ok

  defp validate_currency_pair(_document_currency, _applied_document_currency) do
    {:error,
     {:invalid_payload,
      %{
        applied_document_currency:
          "must match currency because this route does not authenticate exchange-rate authority"
      }}}
  end

  defp validate_application_projection(record, params) do
    status = params["status"]
    supplied_status = params["application_status"]

    supplied_status =
      supplied_status || if(CreditMemoStatus.application_filter?(status), do: status)

    current_applied = Map.get(record, :amount_applied) || Decimal.new(0)

    current_remaining =
      Map.get(record, :amount_remaining) ||
        Decimal.sub(Map.get(record, :total_amount) || Decimal.new(0), current_applied)

    checks = [
      decimal_matches?(params["amount_applied"], current_applied),
      decimal_matches?(params["amount_remaining"], current_remaining),
      supplied_status in [
        nil,
        "",
        Map.get(record, :application_status),
        to_string(Map.get(record, :application_status))
      ]
    ]

    if Enum.all?(checks) do
      :ok
    else
      {:error,
       {:invalid_payload,
        %{
          application_status:
            "cannot change through this route because settlement-edge authority is not claimed"
        }}}
    end
  end

  defp validate_total_against_application(record, params) do
    applied = Map.get(record, :amount_applied) || Decimal.new(0)

    case Decimal.cast(params["total_amount"]) do
      {:ok, total} ->
        if Decimal.compare(total, applied) in [:gt, :eq] do
          :ok
        else
          {:error,
           {:invalid_payload, %{total_amount: "cannot be less than the live applied amount"}}}
        end

      :error ->
        :ok
    end
  end

  defp decimal_matches?(nil, _current), do: true
  defp decimal_matches?("", _current), do: true

  defp decimal_matches?(value, current) do
    case Decimal.cast(value) do
      {:ok, decimal} -> Decimal.equal?(decimal, current)
      :error -> false
    end
  end

  defp maybe_put_approval_status(payload, status) do
    case CreditMemoStatus.parse_approval_status(status) do
      nil -> payload
      approval_status -> Map.put(payload, "approval_status", Atom.to_string(approval_status))
    end
  end

  defp maybe_put_status(payload, status) when status in [nil, ""], do: payload
  defp maybe_put_status(payload, status), do: Map.put(payload, "status", status)
end
