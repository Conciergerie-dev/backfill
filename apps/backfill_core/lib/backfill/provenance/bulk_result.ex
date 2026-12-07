# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.BulkResult do
  @moduledoc "Finalizes a bulk mutation group from its per-document outcomes."

  def finalize(writer, context, results) do
    success_count = Enum.count(results, &match?(%{result: {:ok, _}}, &1))
    failure_count = length(results) - success_count
    status = status(success_count, failure_count)

    case writer.finalize_group(context, status) do
      {:ok, group} -> {:ok, group}
      {:error, :mutation_group_not_found} -> {:ok, nil}
      {:error, reason} -> {:error, reason}
    end
  end

  def status(_success_count, 0), do: :committed
  def status(0, _failure_count), do: :failed
  def status(_success_count, _failure_count), do: :partial
end
