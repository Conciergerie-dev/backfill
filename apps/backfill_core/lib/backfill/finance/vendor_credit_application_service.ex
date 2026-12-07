# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Finance.VendorCreditApplicationService do
  @moduledoc """
  Read-only compatibility boundary for vendor credit applications.

  Application mutations require the registered VendorCredit workflow and atomic
  companion. The legacy mutators remain as fail-closed shims so stale callers cannot
  change canonical, graph, balance, or GL state.
  """

  alias Backfill.DocumentGraph

  @retired_error :legacy_vendor_credit_application_retired

  @doc """
  Rejects the retired vendor-credit application path before reading or writing state.
  """
  @spec apply_credit(struct(), binary(), map()) :: {:error, atom()}
  def apply_credit(_tenant, _vendor_credit_id, _allocations), do: {:error, @retired_error}

  @doc """
  Rejects the retired vendor-credit unapplication path before reading or writing state.
  """
  @spec unapply_credit(struct(), binary(), binary()) :: {:error, atom()}
  def unapply_credit(_tenant, _vendor_credit_id, _bill_id), do: {:error, @retired_error}

  @doc """
  Gets the authenticated applications already persisted for a vendor credit.
  """
  @spec get_applications(binary(), binary()) :: [map()]
  def get_applications(tenant_id, vendor_credit_id) do
    DocumentGraph.get_related(vendor_credit_id, :refunds, tenant_id, direction: :outgoing)
    |> Enum.map(fn %{document_id: bill_id, edge: edge} ->
      %{
        bill_id: bill_id,
        amount: ensure_decimal(edge.metadata["amount"])
      }
    end)
  end

  defp ensure_decimal(%Decimal{} = decimal), do: decimal
  defp ensure_decimal(amount) when is_binary(amount), do: Decimal.new(amount)
  defp ensure_decimal(amount) when is_number(amount), do: Decimal.new(amount)
  defp ensure_decimal(_amount), do: Decimal.new(0)
end
