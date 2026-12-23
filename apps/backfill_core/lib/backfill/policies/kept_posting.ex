# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Policies.KeptPosting do
  @moduledoc """
  Fork: a new vendor bill version keeps the posted entry it would only reverse and repeat.

  Approving or paying a bill creates versions that change nothing in the ledger. The kept entry
  stays attached to the version that posted it.
  """

  alias Backfill.LedgerCI.{ExecutionManifests, SemanticHash}
  alias Backfill.Policies.Execution

  @bill_types ["vendor_bill", "finance.vendor_bill"]

  @doc "Limited to bills posted without approval: other reports read entries by latest version."
  def applies?(version, posting_mode),
    do: posting_mode == :auto_post and version.document_type in @bill_types

  @doc "Whether `version` would post the same accounts, amounts, dates and wording as `entry`."
  def same?(version, policy_meta, tenant, run, entry) do
    %{execution_config: config} =
      ExecutionManifests.resolve(version, policy_meta, tenant, :auto_post)

    case Execution.run(policy_meta.module, version, tenant, :auto_post, config) do
      {:ok, %{entry: attrs, lines: lines}} ->
        candidate =
          attrs |> Execution.journal_entry_attributes(run, version) |> Map.put(:lines, lines)

        effect(candidate, run) == effect(entry, run)

      _no_lines_or_error ->
        false
    end
  end

  defp effect(entry, run) do
    # Version and line ids change with every version without changing the posting.
    lines = Enum.map(entry.lines, &Map.merge(&1, %{source_version_id: nil, source_line_id: nil}))
    semantic = SemanticHash.from_journal_entry(%{entry | lines: lines}, run)

    {entry.entry_date, lines |> Enum.map(& &1.memo) |> Enum.sort(), SemanticHash.hash([semantic])}
  end
end
