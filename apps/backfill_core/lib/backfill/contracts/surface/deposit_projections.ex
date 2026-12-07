# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.Surface.DepositProjections do
  @moduledoc """
  Deposit projection specs derived from the canonical deposit contract.
  """

  alias Backfill.Contracts.Canonical.Deposit, as: CanonicalDepositContract
  alias Backfill.Contracts.ProjectionSupport

  @doc """
  Nested object projection intended for API-style consumers.
  """
  def api do
    ProjectionSupport.object_projection(
      :deposit_api,
      CanonicalDepositContract,
      [
        :id,
        :source_id,
        :source_system,
        :connection_id,
        :document_number,
        :status,
        :currency,
        :total_amount,
        :deposit_date,
        :memo,
        :deposit_to_account_id,
        :deposit_to_account_code,
        :cashback_amount,
        :cashback_account_id,
        :cashback_memo,
        :lines,
        :dimensions,
        :metadata
      ],
      casing: :snake_case,
      rename: %{
        lines: :line_items
      }
    )
  end

  @doc """
  Flat projection for deposit list and dataset consumers.
  """
  def list_view do
    ProjectionSupport.object_projection(
      :deposit_list_view,
      CanonicalDepositContract,
      [
        :deposit_date,
        :document_number,
        :source_id,
        :deposit_to_account_id,
        :total_amount,
        :currency,
        :status,
        :source_system
      ],
      rename: %{
        source_id: :deposit_id
      }
    )
  end

  @doc """
  Nested input projection for deposit API create flows.
  """
  def create_input do
    ProjectionSupport.object_projection(
      :deposit_create_input,
      CanonicalDepositContract,
      [
        :source_id,
        :document_number,
        :status,
        :currency,
        :total_amount,
        :deposit_date,
        :memo,
        :deposit_to_account_id,
        :deposit_to_account_code,
        :cashback_amount,
        :cashback_account_id,
        :cashback_memo,
        :lines,
        :dimensions,
        :metadata
      ],
      rename: %{
        source_id: :deposit_id
      }
    )
  end

  @doc """
  JSON Schema for deposit create inputs.

  `deposit_id` is omitted from `required` because create flows generate one when
  callers do not provide it. `status` is omitted because API callers
  default it differently.
  """
  def create_input_schema do
    ProjectionSupport.create_input_json_schema(
      create_input(),
      drop_required: ["deposit_id", "status"]
    )
  end
end
