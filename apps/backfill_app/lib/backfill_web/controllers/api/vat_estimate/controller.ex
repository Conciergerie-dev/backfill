# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Api.VatEstimate.Controller do
  @moduledoc "Fork: VAT cash estimate of a period from document dates, never a VAT return."
  use BackfillWeb, :controller

  alias Backfill.Vat.Estimate

  plug(BackfillWeb.Plugs.RequireScope, scopes: ["finance:read", "reports:read"])

  action_fallback(BackfillWeb.Api.FallbackController)

  def show(conn, params) do
    with {:ok, start_date} <- parse_date(params, "start_date"),
         {:ok, end_date} <- parse_date(params, "end_date"),
         :ok <- ordered(start_date, end_date),
         {:ok, report} <- Estimate.compute(conn.assigns.current_tenant, start_date, end_date) do
      json(conn, to_json(report))
    end
  end

  defp parse_date(params, key) do
    with value when is_binary(value) <- params[key],
         {:ok, date} <- Date.from_iso8601(value) do
      {:ok, date}
    else
      _invalid -> {:error, {:invalid_payload, %{key => "expected a date YYYY-MM-DD"}}}
    end
  end

  defp ordered(start_date, end_date) do
    if Date.compare(start_date, end_date) == :gt,
      do: {:error, {:invalid_payload, %{"start_date" => "must not be after end_date"}}},
      else: :ok
  end

  defp to_json(report) do
    %{
      object: "vat_estimate",
      start_date: Date.to_iso8601(report.start_date),
      end_date: Date.to_iso8601(report.end_date),
      basis: report.basis,
      currency: report.currency,
      collected: Decimal.to_string(report.collected, :normal),
      deductible: Decimal.to_string(report.deductible, :normal),
      estimate: Decimal.to_string(report.estimate, :normal),
      documents: report.documents,
      drafts: report.drafts,
      not_covered: report.not_covered
    }
  end
end
