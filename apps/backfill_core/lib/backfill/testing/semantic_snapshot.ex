# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Testing.SemanticSnapshot do
  @moduledoc "Stable financial meaning for comparison without UUID/timestamp noise."

  import Ecto.Query

  alias Backfill.Ledger.Reports.TrialBalance
  alias Backfill.Repo
  alias Backfill.Resources.CanonicalVersion
  alias Backfill.Resources.Finance.{Account, JournalEntry}
  alias Backfill.Resources.QuarantineRecord
  alias Backfill.TenantContext
  alias Backfill.Testing.Scenario

  @spec capture(String.t(), Date.t()) :: map()
  def capture(tenant_id, as_of) do
    TenantContext.with(tenant_id, fn -> capture_with_tenant(tenant_id, as_of) end)
  end

  defp capture_with_tenant(tenant_id, as_of) do
    trial_balance = TrialBalance.generate(tenant_id, as_of, assert_balanced?: false)

    account_keys =
      Repo.all(
        from(account in Account,
          where: account.tenant_id == ^tenant_id,
          select: %{
            id: account.id,
            slot: account.slot,
            source_system: account.source_system,
            source_id: account.source_id
          }
        )
      )
      |> Map.new(fn account ->
        key =
          if account.slot do
            "slot:#{account.slot}"
          else
            "source:#{account.source_system}:#{account.source_id}"
          end

        {account.id, key}
      end)

    accounts =
      trial_balance.rows
      |> Enum.map(fn row ->
        %{
          "key" => Map.fetch!(account_keys, row.account_id),
          "name" => row.account_name,
          "type" => row.account_type,
          "debits" => Decimal.to_string(row.debit_total),
          "credits" => Decimal.to_string(row.credit_total)
        }
      end)
      |> Enum.sort_by(& &1["key"])

    documents =
      Repo.all(
        from(version in CanonicalVersion,
          where: version.tenant_id == ^tenant_id and version.latest == true,
          order_by: [asc: version.document_type, asc: version.payload_hash],
          select: %{
            document_type: version.document_type,
            currency: version.currency,
            total_amount: version.total_amount,
            payload_hash: version.payload_hash,
            payload: version.payload,
            status: version.status,
            document_status: version.document_status
          }
        )
      )
      |> Enum.map(fn version ->
        %{
          "document_type" => version.document_type,
          "currency" => version.currency,
          "total_amount" => Decimal.to_string(version.total_amount),
          "source_identity" => source_identity(version.payload),
          "payload_hash" => version.payload_hash,
          "portable_payload_hash" =>
            portable_payload_hash(
              version.document_type,
              version.currency,
              version.total_amount,
              version.payload
            ),
          "status" => Atom.to_string(version.status),
          "document_status" => Atom.to_string(version.document_status)
        }
      end)

    %{
      "schema_version" => 1,
      "as_of" => Date.to_iso8601(as_of),
      "trial_balance" => %{
        "balanced" => trial_balance.balanced?,
        "debits" => Decimal.to_string(trial_balance.totals.debits),
        "credits" => Decimal.to_string(trial_balance.totals.credits),
        "accounts" => accounts
      },
      "documents" => documents,
      "counts" => %{
        "canonical_versions" => count(CanonicalVersion, tenant_id),
        "journal_entries" => count(JournalEntry, tenant_id),
        "quarantine_records" => count(QuarantineRecord, tenant_id)
      }
    }
  end

  @spec diff(map(), map()) :: map()
  def diff(left, right) do
    changes = diff_value(left, right, "$", []) |> Enum.reverse()
    %{"equal" => changes == [], "changes" => changes}
  end

  @spec portable(map()) :: map()
  def portable(snapshot) do
    update_in(snapshot, ["documents"], fn documents ->
      Enum.map(documents, &Map.delete(&1, "payload_hash"))
    end)
  end

  defp count(resource, tenant_id) do
    Repo.one(
      from(row in resource,
        where: row.tenant_id == ^tenant_id,
        select: count(row.id)
      )
    )
  end

  defp diff_value(left, right, _path, changes) when left == right, do: changes

  defp diff_value(left, right, path, changes) when is_map(left) and is_map(right) do
    left
    |> Map.keys()
    |> Kernel.++(Map.keys(right))
    |> Enum.uniq()
    |> Enum.sort()
    |> Enum.reduce(changes, fn key, acc ->
      diff_value(Map.get(left, key), Map.get(right, key), "#{path}.#{key}", acc)
    end)
  end

  defp diff_value(left, right, path, changes) do
    [%{"path" => path, "before" => left, "after" => right} | changes]
  end

  defp portable_payload_hash(document_type, currency, total_amount, payload) do
    portable = %{
      "document_type" => document_type,
      "source_identity" => source_identity(payload),
      "currency" => currency,
      "total_amount" => Decimal.to_string(total_amount)
    }

    Scenario.hash(portable)
  end

  defp source_identity(payload) do
    Enum.find_value(
      ~w(source_id invoice_id expense_id payment_id bill_id receipt_id transfer_id credit_memo_id deposit_id),
      fn field -> payload[field] end
    )
  end
end
