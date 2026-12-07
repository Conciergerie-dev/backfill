# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Mix.Tasks.Backfill.Totals.Report do
  @moduledoc """
  Reports canonical totals migration status for a tenant.

  This task wraps `Backfill.Platform.TotalsReconciliation` so operators can
  inspect how much legacy compatibility data remains for workflow-backed
  documents.

  ## Usage

      cd apps/backfill_core && mix backfill.totals.report --tenant <tenant-id>
      cd apps/backfill_core && mix backfill.totals.report --tenant <tenant-id> --legacy-only
      cd apps/backfill_core && mix backfill.totals.report --tenant <tenant-id> --document-type invoice
      cd apps/backfill_core && mix backfill.totals.report --tenant <tenant-id> --json

  ## Options

    * `--tenant` - Tenant UUID to report on (required)
    * `--document-type` - Filter to a supported doctype (repeatable). Supported:
      invoice, sales_receipt, vendor_bill, credit_memo, vendor_credit, quote,
      sales_order, purchase_order, refund_receipt, expense.
    * `--tolerance` - Decimal tolerance for reconciliation classification (default: `0.01`)
    * `--legacy-only` - Show only rows whose latest payload still includes legacy totals
    * `--non-match-only` - Show only rows needing attention (`mismatch`, `needs_review`, `identity_broken`)
    * `--json` - Emit machine-readable JSON instead of human-readable text
  """
  use Mix.Task
  use Boundary, check: [in: false, out: false]

  alias Backfill.Platform.TotalsReconciliation
  alias Decimal, as: D

  @shortdoc "Reports totals migration status for a tenant"
  @supported_types TotalsReconciliation.supported_types()
                   |> Enum.map(&Atom.to_string/1)
  @attention_classifications [:mismatch, :needs_review, :identity_broken]

  @impl Mix.Task
  def run(args) do
    Mix.Task.run("app.start")

    {opts, _rest} =
      OptionParser.parse!(args,
        strict: [
          tenant: :string,
          document_type: :keep,
          tolerance: :string,
          legacy_only: :boolean,
          non_match_only: :boolean,
          json: :boolean
        ]
      )

    tenant_id = Keyword.get(opts, :tenant) || Mix.raise("--tenant is required")
    document_types = parse_document_types(Keyword.get_values(opts, :document_type))
    tolerance = parse_tolerance(Keyword.get(opts, :tolerance, "0.01"))

    report =
      TotalsReconciliation.report(tenant_id,
        document_types: document_types,
        tolerance: tolerance
      )

    shown_rows =
      report.rows
      |> maybe_filter_legacy_only(Keyword.get(opts, :legacy_only, false))
      |> maybe_filter_non_match_only(Keyword.get(opts, :non_match_only, false))

    payload =
      build_output_payload(
        tenant_id,
        report,
        shown_rows,
        document_types,
        tolerance,
        %{
          legacy_only: Keyword.get(opts, :legacy_only, false),
          non_match_only: Keyword.get(opts, :non_match_only, false)
        }
      )

    if Keyword.get(opts, :json, false) do
      Mix.shell().info(Jason.encode!(payload, pretty: true))
    else
      Mix.shell().info(render_human(payload))
    end
  end

  defp parse_document_types([]), do: TotalsReconciliation.supported_types()

  defp parse_document_types(values) do
    values
    |> Enum.flat_map(&String.split(&1, ",", trim: true))
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
    |> Enum.map(fn value ->
      if value in @supported_types do
        String.to_existing_atom(value)
      else
        Mix.raise(
          "--document-type must be one of #{Enum.join(@supported_types, ", ")}; got: #{value}"
        )
      end
    end)
    |> Enum.uniq()
  end

  defp parse_tolerance(value) do
    try do
      D.new(value)
    rescue
      _ -> Mix.raise("--tolerance must be a decimal string; got: #{inspect(value)}")
    end
  end

  defp maybe_filter_legacy_only(rows, false), do: rows

  defp maybe_filter_legacy_only(rows, true),
    do: Enum.filter(rows, &(not is_nil(&1.compatibility_totals)))

  defp maybe_filter_non_match_only(rows, false), do: rows

  defp maybe_filter_non_match_only(rows, true) do
    Enum.filter(rows, &(&1.classification in @attention_classifications))
  end

  defp build_output_payload(tenant_id, report, shown_rows, document_types, tolerance, filters) do
    %{
      tenant_id: tenant_id,
      classified_at: DateTime.to_iso8601(report.classified_at),
      tolerance: D.to_string(tolerance),
      requested_document_types: Enum.map(document_types, &Atom.to_string/1),
      filters: filters,
      scanned_counts: normalize_counts(report.counts),
      shown_counts: row_counts(shown_rows),
      by_document_type: counts_by_document_type(shown_rows),
      rows: Enum.map(shown_rows, &normalize_row/1)
    }
  end

  defp row_counts(rows) do
    classifications =
      rows
      |> Enum.frequencies_by(&Atom.to_string(&1.classification))

    %{
      "total" => length(rows),
      "legacy_payload_rows" => Enum.count(rows, &(not is_nil(&1.compatibility_totals))),
      "match" => Map.get(classifications, "match", 0),
      "within_tolerance" => Map.get(classifications, "within_tolerance", 0),
      "mismatch" => Map.get(classifications, "mismatch", 0),
      "needs_review" => Map.get(classifications, "needs_review", 0),
      "identity_broken" => Map.get(classifications, "identity_broken", 0)
    }
  end

  defp counts_by_document_type(rows) do
    rows
    |> Enum.group_by(&Atom.to_string(&1.document_type))
    |> Map.new(fn {document_type, type_rows} -> {document_type, row_counts(type_rows)} end)
  end

  defp normalize_counts(counts) when is_map(counts) do
    counts
    |> Enum.map(fn {key, value} -> {to_string(key), value} end)
    |> Map.new()
  end

  defp normalize_row(row) when is_map(row) do
    row
    |> Enum.map(fn {key, value} -> {to_string(key), normalize_value(value)} end)
    |> Map.new()
  end

  defp normalize_value(%D{} = value), do: D.to_string(value)
  defp normalize_value(%DateTime{} = value), do: DateTime.to_iso8601(value)
  defp normalize_value(value) when is_atom(value), do: Atom.to_string(value)

  defp normalize_value(value) when is_map(value) do
    value
    |> Enum.map(fn {key, nested} -> {to_string(key), normalize_value(nested)} end)
    |> Map.new()
  end

  defp normalize_value(value) when is_list(value), do: Enum.map(value, &normalize_value/1)
  defp normalize_value(value), do: value

  defp render_human(payload) do
    lines =
      [
        "Tenant: #{payload.tenant_id}",
        "Classified At: #{payload.classified_at}",
        "Tolerance: #{payload.tolerance}",
        "Document Types: #{Enum.join(payload.requested_document_types, ", ")}",
        "Filters: #{render_filters(payload.filters)}",
        "",
        "Scanned Counts:",
        render_count_lines(payload.scanned_counts),
        "",
        "Shown Counts:",
        render_count_lines(payload.shown_counts),
        "",
        "By Document Type:",
        render_type_lines(payload.by_document_type)
      ]
      |> List.flatten()

    detail_lines =
      if payload.filters.legacy_only or payload.filters.non_match_only do
        ["", "Rows:"] ++ render_row_lines(payload.rows)
      else
        []
      end

    (lines ++ detail_lines)
    |> Enum.join("\n")
    |> String.trim_trailing()
  end

  defp render_filters(%{legacy_only: legacy_only, non_match_only: non_match_only}) do
    [legacy_only && "legacy_only", non_match_only && "non_match_only"]
    |> Enum.reject(&is_nil/1)
    |> case do
      [] -> "none"
      filters -> Enum.join(filters, ", ")
    end
  end

  defp render_count_lines(counts) do
    [
      "  total: #{counts["total"]}",
      "  legacy_payload_rows: #{counts["legacy_payload_rows"]}",
      "  match: #{counts["match"]}",
      "  within_tolerance: #{counts["within_tolerance"]}",
      "  mismatch: #{counts["mismatch"]}",
      "  needs_review: #{counts["needs_review"]}",
      "  identity_broken: #{counts["identity_broken"]}"
    ]
  end

  defp render_type_lines(by_document_type) when map_size(by_document_type) == 0, do: ["  none"]

  defp render_type_lines(by_document_type) do
    Enum.flat_map(by_document_type, fn {document_type, counts} ->
      [
        "  #{document_type}:",
        "    total: #{counts["total"]}",
        "    legacy_payload_rows: #{counts["legacy_payload_rows"]}",
        "    mismatch: #{counts["mismatch"]}",
        "    needs_review: #{counts["needs_review"]}",
        "    identity_broken: #{counts["identity_broken"]}"
      ]
    end)
  end

  defp render_row_lines([]), do: ["  none"]

  defp render_row_lines(rows) do
    Enum.map(rows, fn row ->
      "  #{row["document_type"]}:#{row["document_id"]} source=#{row["source_id"]} classification=#{row["classification"]} legacy_payload=#{not is_nil(row["compatibility_totals"])}"
    end)
  end
end
