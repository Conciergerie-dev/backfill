# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Mix.Tasks.Backfill.Totals.BackfillRollups do
  @moduledoc """
  Backfills persisted workflow-backed document rollup fields from reconciled
  totals sources.

  This task is dry-run by default. Pass `--apply` to write persisted row
  rollups. It updates first-class row rollups only and leaves canonical payload
  history unchanged.

  ## Usage

      cd apps/backfill_core && mix backfill.totals.backfill_rollups --tenant <tenant-id>
      cd apps/backfill_core && mix backfill.totals.backfill_rollups --tenant <tenant-id> --apply
      cd apps/backfill_core && mix backfill.totals.backfill_rollups --tenant <tenant-id> --apply --yes
      cd apps/backfill_core && mix backfill.totals.backfill_rollups --tenant <tenant-id> --document-type invoice --limit 25
      cd apps/backfill_core && mix backfill.totals.backfill_rollups --tenant <tenant-id> --json

  `--apply` writes to persisted rollup columns on every matching document for
  the given tenant and the selected doctypes. It requires interactive
  confirmation unless `--yes` is passed.

  `--limit N` caps the number of rows written in a single run. The full tenant
  is still classified (`scanned` count is unchanged) so the report is complete,
  but excess candidates are reported with status `deferred` and left for a
  subsequent run — this keeps scan/apply counts consistent across repeated
  invocations.

  Supported doctypes: invoice, sales_receipt, vendor_bill, credit_memo,
  vendor_credit, quote, sales_order, purchase_order, refund_receipt, expense.
  """

  use Mix.Task
  use Boundary, check: [in: false, out: false]

  alias Backfill.Platform.TotalsRollupBackfill
  alias Decimal, as: D

  @shortdoc "Backfills document rollup fields from reconciled totals"
  @supported_types TotalsRollupBackfill.supported_types()
                   |> Enum.map(&Atom.to_string/1)

  @impl Mix.Task
  def run(args) do
    Mix.Task.run("app.start")

    {opts, _rest} =
      OptionParser.parse!(args,
        strict: [
          tenant: :string,
          document_type: :keep,
          tolerance: :string,
          limit: :integer,
          apply: :boolean,
          yes: :boolean,
          json: :boolean
        ]
      )

    tenant_id = Keyword.get(opts, :tenant) || Mix.raise("--tenant is required")
    document_types = parse_document_types(Keyword.get_values(opts, :document_type))
    tolerance = parse_tolerance(Keyword.get(opts, :tolerance, "0.01"))
    apply? = Keyword.get(opts, :apply, false)

    if apply? and not Keyword.get(opts, :yes, false) do
      confirm_apply!(tenant_id, document_types)
    end

    result =
      TotalsRollupBackfill.run(tenant_id,
        document_types: document_types,
        tolerance: tolerance,
        limit: Keyword.get(opts, :limit),
        apply: apply?
      )

    payload = build_output_payload(result)

    if Keyword.get(opts, :json, false) do
      Mix.shell().info(Jason.encode!(payload, pretty: true))
    else
      Mix.shell().info(render_human(payload))
    end
  end

  defp parse_document_types([]), do: TotalsRollupBackfill.supported_types()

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

  defp confirm_apply!(tenant_id, document_types) do
    types = document_types |> Enum.map(&Atom.to_string/1) |> Enum.join(", ")

    prompt = """
    About to WRITE persisted rollup columns on every matching document.
    Tenant:         #{tenant_id}
    Document types: #{types}
    Mix env:        #{Mix.env()}

    Proceed?
    """

    unless Mix.shell().yes?(String.trim_trailing(prompt)) do
      Mix.raise("Aborted. Re-run with --yes to skip this prompt.")
    end
  end

  defp parse_tolerance(value) do
    try do
      D.new(value)
    rescue
      _ -> Mix.raise("--tolerance must be a decimal string; got: #{inspect(value)}")
    end
  end

  defp build_output_payload(result) do
    %{
      tenant_id: result.tenant_id,
      classified_at: DateTime.to_iso8601(result.classified_at),
      tolerance: result.tolerance,
      requested_document_types: Enum.map(result.requested_document_types, &Atom.to_string/1),
      apply: result.apply?,
      counts: result.counts,
      rows:
        result.rows
        |> Enum.reject(&(&1.status == :noop))
        |> Enum.map(&normalize_row/1)
    }
  end

  defp normalize_row(row) do
    row
    |> Map.take([
      :document_type,
      :document_id,
      :source_id,
      :classification,
      :status,
      :reason,
      :replacement_source,
      :backfill_totals,
      :updated_rollups
    ])
    |> Enum.map(fn {key, value} -> {to_string(key), normalize_value(value)} end)
    |> Map.new()
  end

  defp normalize_value(%D{} = value), do: D.to_string(value)
  defp normalize_value(value) when is_atom(value), do: Atom.to_string(value)

  defp normalize_value({key, value}) when is_atom(key) do
    %{Atom.to_string(key) => normalize_value(value)}
  end

  defp normalize_value(value) when is_tuple(value),
    do: value |> Tuple.to_list() |> Enum.map(&normalize_value/1)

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
        "Mode: #{if(payload.apply, do: "apply", else: "dry-run")}",
        "",
        "Counts:",
        render_count_lines(payload.counts),
        "",
        "Rows:",
        render_row_lines(payload.rows)
      ]
      |> List.flatten()

    lines
    |> Enum.join("\n")
    |> String.trim_trailing()
  end

  defp render_count_lines(counts) do
    by_type = counts["by_document_type"] || %{}

    type_lines =
      by_type
      |> Enum.sort_by(fn {type, _} -> type end)
      |> Enum.map(fn {type, count} -> "    #{type}: #{count}" end)

    [
      "  scanned: #{counts["scanned"]}",
      "  legacy_payload_rows: #{counts["legacy_payload_rows"]}",
      "  by_document_type:"
    ] ++
      type_lines ++
      [
        "  candidates: #{counts["candidates"]}",
        "  applied: #{counts["applied"]}",
        "  noop: #{counts["noop"]}",
        "  blocked: #{counts["blocked"]}",
        "  failed: #{counts["failed"]}",
        "  deferred: #{counts["deferred"]}"
      ]
  end

  defp render_row_lines([]), do: ["  none"]

  defp render_row_lines(rows) do
    Enum.map(rows, fn row ->
      "  #{row["document_type"]}:#{row["document_id"]} classification=#{row["classification"]} status=#{row["status"]} source=#{row["replacement_source"] || "n/a"} reason=#{render_reason(row["reason"])}"
    end)
  end

  defp render_reason(%{"unsafe_classification" => classification}),
    do: "unsafe_classification:#{classification}"

  defp render_reason(%{"update_failed" => reason}), do: "update_failed:#{reason}"

  defp render_reason(%{"document_lookup_failed" => reason}),
    do: "document_lookup_failed:#{reason}"

  defp render_reason(reason) when is_binary(reason), do: reason
  defp render_reason(reason), do: inspect(reason)
end
