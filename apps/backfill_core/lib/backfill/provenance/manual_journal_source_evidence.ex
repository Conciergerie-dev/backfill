# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.ManualJournalSourceEvidence do
  @moduledoc """
  Explicit source authentication for inbox bank-statement JournalEntry commands.

  Causation is the exact tenant task, transaction ordinal, extraction snapshot,
  selected bank mapping, and command target. Dates, amounts, memo similarity,
  chronology, and expected-base lineage are never accepted as substitutes.
  """

  import Ecto.Query

  alias Backfill.Provenance.Digest
  alias Backfill.Repo
  alias Backfill.Resources.Inbox.Task

  @doc "Builds bounded evidence from the server-loaded review task and exact transaction."
  def build(%Task{} = task, transaction, index, bindings)
      when is_map(transaction) and is_integer(index) and index >= 0 and is_map(bindings) do
    evidence = %{
      "kind" => "inbox_bank_statement_transaction",
      "schema_version" => 1,
      "tenant_id" => task.tenant_id,
      "task_id" => task.id,
      "task_type" => Atom.to_string(task.task_type),
      "task_source_id" => task.source_id,
      "task_source_type" => task.source_type,
      "upload_id" => get_in(task.metadata || %{}, ["upload_id"]),
      "filename" => get_in(task.metadata || %{}, ["filename"]),
      "transaction_index" => index,
      "transaction_digest" => Digest.component("bank-statement-transaction", transaction),
      "bank_account_id" => Map.fetch!(bindings, :bank_account_id),
      "debit_account_id" => Map.fetch!(bindings, :debit_account_id),
      "credit_account_id" => Map.fetch!(bindings, :credit_account_id),
      "target_locator" => %{
        "connection_id" => Map.get(bindings, :connection_id),
        "source_id" => Map.fetch!(bindings, :source_id),
        "source_system" => Map.fetch!(bindings, :source_system)
      }
    }

    Map.put(evidence, "source_digest", source_digest(evidence))
  end

  @doc "Re-authenticates initial evidence under a tenant-scoped row lock."
  def authenticate(_tenant_id, nil, _payload), do: {:ok, nil}

  def authenticate(tenant_id, %{"kind" => "inbox_bank_statement_transaction"} = evidence, payload)
      when is_binary(tenant_id) and is_map(payload) do
    with true <- evidence["tenant_id"] == tenant_id,
         true <- source_digest(Map.delete(evidence, "source_digest")) == evidence["source_digest"],
         %Task{} = task <- locked_task(tenant_id, evidence["task_id"]),
         true <- task.task_type == :document_review,
         true <- task.status in [:open, :in_progress],
         true <- evidence["task_type"] == "document_review",
         true <- evidence["task_source_id"] == task.source_id,
         true <- evidence["task_source_type"] == task.source_type,
         true <- evidence["upload_id"] == get_in(task.metadata || %{}, ["upload_id"]),
         true <- evidence["filename"] == get_in(task.metadata || %{}, ["filename"]),
         {:ok, transaction} <- transaction_at(task, evidence["transaction_index"]),
         true <-
           evidence["transaction_digest"] ==
             Digest.component("bank-statement-transaction", transaction),
         true <- get_in(payload, ["metadata", "statement_transaction"]) == transaction,
         true <- evidence["target_locator"] == target_locator(payload),
         true <- evidence_accounts_match_payload?(evidence, payload) do
      {:ok, evidence}
    else
      false -> {:error, :manual_journal_source_evidence_changed}
      nil -> {:error, :manual_journal_source_task_missing}
      {:error, _reason} = error -> error
    end
  end

  def authenticate(_tenant_id, _evidence, _payload),
    do: {:error, :manual_journal_source_evidence_invalid}

  defp locked_task(tenant_id, task_id) do
    Task
    |> where([task], task.tenant_id == ^tenant_id and task.id == ^task_id)
    |> lock("FOR SHARE")
    |> Repo.one()
  end

  defp transaction_at(task, index) do
    task.metadata
    |> Map.get("transactions", [])
    |> Enum.fetch(index)
  end

  defp target_locator(payload) do
    %{
      "connection_id" => payload["connection_id"],
      "source_id" => payload["source_id"],
      "source_system" => payload["source_system"]
    }
  end

  defp evidence_accounts_match_payload?(evidence, payload) do
    account_ids = payload |> Map.get("lines", []) |> Enum.map(& &1["account_id"]) |> MapSet.new()

    MapSet.equal?(
      account_ids,
      MapSet.new([evidence["debit_account_id"], evidence["credit_account_id"]])
    ) and evidence["bank_account_id"] in account_ids
  end

  defp source_digest(evidence) do
    Digest.component("manual-journal-source-evidence", Map.delete(evidence, "source_digest"))
  end
end
