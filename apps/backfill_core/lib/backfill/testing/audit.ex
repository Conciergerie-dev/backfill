# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Testing.Audit do
  @moduledoc "Runs structured accounting, reporting, tenancy, and operations invariants."

  alias Backfill.TenantContext
  alias Backfill.Testing.Audit.{Ledger, Operations, Reports}
  alias Backfill.Testing.{Check, SemanticSnapshot}

  @default_checks [
    "ledger.balanced",
    "ledger.transaction_currency_balanced",
    "ledger.no_silent_posting_gaps",
    "ledger.account_ownership",
    "ledger.source_identities_unique",
    "ledger.reversals_preserve_provenance",
    "subledger.ar_reconciles",
    "subledger.ap_reconciles",
    "reports.financial_statements_reconcile",
    "operations.no_unexpected_quarantine",
    "operations.no_failed_jobs",
    "operations.no_unexpected_inbox",
    "operations.cursors_consistent",
    "operations.audit_attribution",
    "operations.no_unexpected_egress",
    "tenancy.rls_enforced"
  ]

  @spec default_checks() :: [String.t()]
  def default_checks, do: @default_checks

  @spec run(struct(), [String.t() | map()], keyword()) :: map()
  def run(tenant, assertions \\ @default_checks, opts \\ []) do
    as_of = Keyword.get(opts, :as_of, Date.utc_today())

    expected_ids = %{
      quarantine: Keyword.get(opts, :expected_quarantine_ids, []),
      inbox_task: Keyword.get(opts, :expected_inbox_task_ids, [])
    }

    TenantContext.with(tenant.id, fn ->
      checks =
        Enum.map(
          assertions,
          &run_assertion(&1, tenant.id, as_of, expected_ids)
        )

      failed? =
        Enum.any?(checks, fn check ->
          check["severity"] == "error" and check["status"] in ["failed", "error"]
        end)

      %{
        "status" => if(failed?, do: "failed", else: "passed"),
        "tenant_id" => tenant.id,
        "as_of" => Date.to_iso8601(as_of),
        "checks" => checks,
        "snapshot" => SemanticSnapshot.capture(tenant.id, as_of)
      }
    end)
  end

  defp run_assertion(assertion, tenant_id, as_of, expected_ids) do
    {id, severity} = normalize_assertion(assertion)

    try do
      id
      |> dispatch(tenant_id, as_of, expected_ids)
      |> Map.put("severity", severity)
    rescue
      error -> Check.error(id, error) |> Map.put("severity", severity)
    end
  end

  defp dispatch("operations.no_unexpected_quarantine", tenant_id, _as_of, expected_ids),
    do: Operations.no_unexpected_quarantine(tenant_id, expected_ids.quarantine)

  defp dispatch("operations.no_unexpected_inbox", tenant_id, _as_of, expected_ids),
    do: Operations.no_unexpected_inbox(tenant_id, expected_ids.inbox_task)

  defp dispatch(id, tenant_id, as_of, _expected_ids),
    do: dispatch(id, tenant_id, as_of)

  defp dispatch("ledger.balanced", tenant_id, _as_of), do: Ledger.balanced(tenant_id)

  defp dispatch("ledger.transaction_currency_balanced", tenant_id, _as_of),
    do: Ledger.transaction_currency_balanced(tenant_id)

  defp dispatch("ledger.no_silent_posting_gaps", tenant_id, _as_of),
    do: Ledger.no_silent_posting_gaps(tenant_id)

  defp dispatch("ledger.account_ownership", tenant_id, _as_of),
    do: Ledger.account_ownership(tenant_id)

  defp dispatch("ledger.source_identities_unique", tenant_id, _as_of),
    do: Ledger.source_identities_unique(tenant_id)

  defp dispatch("ledger.reversals_preserve_provenance", tenant_id, _as_of),
    do: Ledger.reversals_preserve_provenance(tenant_id)

  defp dispatch("subledger.ar_reconciles", tenant_id, as_of),
    do: Reports.ar_reconciles(tenant_id, as_of)

  defp dispatch("subledger.ap_reconciles", tenant_id, as_of),
    do: Reports.ap_reconciles(tenant_id, as_of)

  defp dispatch("reports.financial_statements_reconcile", tenant_id, as_of),
    do: Reports.financial_statements_reconcile(tenant_id, as_of)

  defp dispatch("operations.no_failed_jobs", tenant_id, _as_of),
    do: Operations.no_failed_jobs(tenant_id)

  defp dispatch("operations.cursors_consistent", tenant_id, _as_of),
    do: Operations.cursors_consistent(tenant_id)

  defp dispatch("operations.audit_attribution", tenant_id, _as_of),
    do: Operations.audit_attribution(tenant_id)

  defp dispatch("operations.no_unexpected_egress", tenant_id, _as_of),
    do: Operations.no_unexpected_egress(tenant_id)

  defp dispatch("tenancy.rls_enforced", _tenant_id, _as_of), do: Operations.rls_enforced()

  defp dispatch(id, _tenant_id, _as_of) do
    Check.result(id, false,
      actual: %{registered: false},
      expected: %{registered: true},
      message: "unknown audit check ID"
    )
  end

  defp normalize_assertion(id) when is_binary(id), do: {id, "error"}

  defp normalize_assertion(%{"id" => id} = assertion),
    do: {id, assertion["severity"] || "error"}
end
