# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Finance.CreditMemoApplicationService do
  @moduledoc """
  Read-only compatibility boundary for credit memo applications.

  Application mutations require the registered CreditMemo workflow and atomic
  companion. The legacy mutators remain as fail-closed shims so stale callers cannot
  change canonical, graph, balance, or GL state.
  """

  alias Backfill.DocumentGraph

  @retired_error :legacy_credit_memo_application_retired

  @doc """
  Rejects the retired credit application path before reading or writing state.
  """
  @spec apply_credit(struct(), binary(), map()) :: {:error, atom()}
  def apply_credit(_tenant, _credit_memo_id, _allocations), do: {:error, @retired_error}

  @doc """
  Rejects the retired credit unapplication path before reading or writing state.
  """
  @spec unapply_credit(struct(), binary(), binary()) :: {:error, atom()}
  def unapply_credit(_tenant, _credit_memo_id, _invoice_id), do: {:error, @retired_error}

  @doc """
  Gets the authenticated applications already persisted for a credit memo.
  """
  @spec get_applications(binary(), binary()) :: [map()]
  def get_applications(tenant_id, credit_memo_id) do
    DocumentGraph.get_settled_documents(credit_memo_id, tenant_id)
    |> Enum.map(fn %{document_id: invoice_id, edge: edge} ->
      %{
        invoice_id: invoice_id,
        amount: ensure_decimal(edge.metadata["amount"])
      }
    end)
  end

  defp ensure_decimal(%Decimal{} = decimal), do: decimal
  defp ensure_decimal(amount) when is_binary(amount), do: Decimal.new(amount)
  defp ensure_decimal(amount) when is_number(amount), do: Decimal.new(amount)
  defp ensure_decimal(_amount), do: Decimal.new(0)
end
