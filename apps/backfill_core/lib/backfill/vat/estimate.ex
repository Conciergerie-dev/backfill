# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Vat.Estimate do
  @moduledoc """
  Fork: the VAT cash estimate of a period, read from the latest canonical version of each
  document dated in it (drafts included, voided and tombstoned documents excluded).
  """

  import Ecto.Query

  alias Backfill.Repo
  alias Backfill.Resources.CanonicalVersion
  alias Backfill.Resources.Finance.{CreditMemo, Expense, Invoice, SalesReceipt, VendorBill}
  alias Backfill.Resources.Finance.VendorCredit
  alias Backfill.Vat.Estimate.Summary

  @resources [
    {"invoice", Invoice},
    {"sales_receipt", SalesReceipt},
    {"credit_memo", CreditMemo},
    {"vendor_bill", VendorBill},
    {"expense", Expense},
    {"vendor_credit", VendorCredit}
  ]

  @spec compute(map(), Date.t(), Date.t()) :: {:ok, map()}
  def compute(tenant, start_date, end_date) do
    documents =
      Repo.with_tenant(tenant.id, fn ->
        Enum.flat_map(@resources, fn {type, resource} ->
          tenant.id
          |> period_query(resource, start_date, end_date)
          |> Repo.all()
          |> Enum.map(&to_doc(&1, type))
        end)
      end)

    report =
      documents
      |> Summary.summarize(Map.get(tenant, :vat_settings), tenant.functional_currency || "EUR")
      |> Map.merge(%{start_date: start_date, end_date: end_date, basis: "document_date"})

    {:ok, report}
  end

  defp period_query(tenant_id, resource, start_date, end_date) do
    from(record in resource,
      join: version in CanonicalVersion,
      on: version.document_id == record.id and version.latest == true,
      where:
        record.tenant_id == ^tenant_id and version.tenant_id == ^tenant_id and
          record.approval_status != :void and version.version_type != :tombstone and
          version.document_date >= ^start_date and version.document_date <= ^end_date and
          not fragment("COALESCE((?->>'tombstone')::boolean, false)", version.payload),
      select: %{
        currency: version.currency,
        total: version.total_amount,
        payload: version.payload,
        approval_status: record.approval_status
      }
    )
  end

  # The resource's own approval status says whether the document is still a draft.
  defp to_doc(row, type) do
    payload = Map.put(row.payload || %{}, "approval_status", to_string(row.approval_status))
    %{document_type: type, currency: row.currency, total: row.total, payload: payload}
  end
end
