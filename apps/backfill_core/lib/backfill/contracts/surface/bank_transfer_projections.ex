# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.Surface.BankTransferProjections do
  @moduledoc """
  Bank transfer projection specs derived from the canonical bank transfer contract.
  """

  alias Backfill.Contracts.Canonical.BankTransfer, as: CanonicalBankTransferContract
  alias Backfill.Contracts.ProjectionSupport

  @doc """
  Nested object projection intended for API-style consumers.
  """
  def api do
    ProjectionSupport.object_projection(
      :bank_transfer_api,
      CanonicalBankTransferContract,
      [
        :id,
        :source_id,
        :source_system,
        :transfer_number,
        :amount,
        :currency,
        :destination_amount,
        :destination_currency,
        :exchange_rate,
        :residual_account_id,
        :residual_type,
        :transfer_date,
        :memo,
        :from_account_id,
        :from_account_code,
        :to_account_id,
        :to_account_code,
        :status,
        :approved_at,
        :approved_by,
        :dimensions,
        :metadata
      ],
      casing: :snake_case
    )
  end

  @doc """
  Flat projection for bank transfer list and dataset consumers.
  """
  def list_view do
    ProjectionSupport.object_projection(
      :bank_transfer_list_view,
      CanonicalBankTransferContract,
      [
        :transfer_date,
        :transfer_number,
        :source_id,
        :from_account_id,
        :to_account_id,
        :amount,
        :currency,
        :status,
        :source_system,
        :memo
      ],
      rename: %{
        source_id: :transfer_id
      }
    )
  end

  @doc """
  Nested input projection for bank transfer API create flows.
  """
  def create_input do
    ProjectionSupport.object_projection(
      :bank_transfer_create_input,
      CanonicalBankTransferContract,
      [
        :source_id,
        :transfer_number,
        :amount,
        :currency,
        :transfer_date,
        :memo,
        :from_account_id,
        :to_account_id,
        :metadata
      ],
      rename: %{
        source_id: :transfer_id
      }
    )
  end

  @doc """
  JSON Schema for bank transfer create inputs.

  `transfer_id` is omitted from `required` because create flows generate one
  when callers do not provide it. `status` is omitted because callers default
  it differently.
  """
  def create_input_schema do
    ProjectionSupport.create_input_json_schema(
      create_input(),
      drop_required: ["transfer_id", "status"]
    )
  end
end
