# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Mix.Tasks.Backfill.Fx.Revaluation do
  @moduledoc """
  Preview or manually post foreign-currency revaluation for one tenant.

      mix backfill.fx.revaluation --tenant TENANT_UUID --period-end 2026-07-31
      BACKFILL_FX_OPERATOR_TOKEN=... BACKFILL_FX_COMMAND_ID=... \
        mix backfill.fx.revaluation --tenant TENANT_UUID --period-end 2026-07-31 --post

  The bearer token is accepted only from `BACKFILL_FX_OPERATOR_TOKEN`; passing a
  credential on argv is rejected so it cannot leak through the process list.
  `BACKFILL_FX_COMMAND_ID` is an idempotency key, not an actor identity.
  Automatic scheduling is intentionally not configured.
  """

  use Mix.Task
  use Boundary, check: [in: false, out: false]

  alias Backfill.Finance.{FxRevaluation, FxRevaluationOperator}

  @shortdoc "Preview or post period-end FX revaluation"

  @impl Mix.Task
  def run(args) do
    reject_credential_argv!(args)
    Mix.Task.run("app.start")

    {opts, _rest, invalid} =
      OptionParser.parse(args,
        strict: [tenant: :string, period_end: :string, post: :boolean]
      )

    if invalid != [], do: Mix.raise("invalid options: #{inspect(invalid)}")

    tenant_id = opts[:tenant] || Mix.raise("--tenant is required")
    period_end = parse_date!(opts[:period_end])

    result =
      if opts[:post] do
        token = System.get_env("BACKFILL_FX_OPERATOR_TOKEN")
        command_key = System.get_env("BACKFILL_FX_COMMAND_ID")

        with {:ok, operator} <- FxRevaluationOperator.authenticate(token, tenant_id) do
          FxRevaluation.post(tenant_id, period_end,
            operator: operator,
            command_key: command_key,
            command: %{
              "task" => "mix backfill.fx.revaluation",
              "arguments" => %{
                "tenant" => tenant_id,
                "period_end" => Date.to_iso8601(period_end),
                "post" => true
              },
              "command_key_digest_only" => true,
              "schema_version" => 1
            }
          )
        end
      else
        FxRevaluation.preview(tenant_id, period_end)
      end

    case result do
      {:ok, report} -> print_report(report, opts[:post] || false)
      {:error, reason} -> Mix.raise("FX revaluation failed: #{inspect(reason)}")
    end
  end

  defp print_report(report, posted?) do
    Mix.shell().info(
      "FX revaluation #{if(posted?, do: "post", else: "preview")} " <>
        "tenant=#{report.tenant_id} period_end=#{report.period_end} " <>
        "functional_currency=#{report.functional_currency}"
    )

    Enum.each(report.resolved, fn item ->
      Mix.shell().info(
        Enum.join(
          [
            "resolved",
            item.exposure_type,
            item.account_id,
            item.exposure_reference,
            item.transaction_currency,
            "native=#{item.native_balance}",
            "carrying=#{item.functional_carrying_amount}",
            "rate=#{item.closing_rate}",
            "rate_date=#{item.closing_rate_date}",
            "rate_source=#{item.closing_rate_source}",
            "remeasured=#{item.remeasured_functional_amount}",
            "adjustment=#{item.adjustment_amount}"
          ],
          " "
        )
      )
    end)

    Enum.each(report.unresolved, fn item ->
      Mix.shell().error(
        "unresolved #{item.exposure_type} account=#{item.account_id} " <>
          "reference=#{item.exposure_reference} currency=#{item.transaction_currency} " <>
          "reason=#{item.error}"
      )
    end)

    Mix.shell().info(
      "resolved=#{length(report.resolved)} unresolved=#{length(report.unresolved)} " <>
        "proposed_lines=#{report.proposed_line_count} net_adjustment=#{report.net_adjustment}"
    )

    if posted? do
      Mix.shell().info("posted=#{length(report.posted)} failed=#{length(report.failed)}")
    end
  end

  defp parse_date!(nil), do: Mix.raise("--period-end is required")

  defp parse_date!(value) do
    case Date.from_iso8601(value) do
      {:ok, date} -> date
      {:error, _reason} -> Mix.raise("--period-end must use YYYY-MM-DD")
    end
  end

  defp reject_credential_argv!(args) do
    if Enum.any?(args, fn arg ->
         arg == "--operator-token" or String.starts_with?(arg, "--operator-token=") or
           arg == "--api-token" or String.starts_with?(arg, "--api-token=")
       end) do
      Mix.raise("FX operator credentials are forbidden on argv; use BACKFILL_FX_OPERATOR_TOKEN")
    end
  end
end
