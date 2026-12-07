# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.Surface.PaymentProjections do
  @moduledoc """
  Payment-first projection specs derived from the canonical payment contract.
  """

  alias Backfill.Contracts.Canonical.Payment, as: CanonicalPaymentContract
  alias Backfill.Contracts.ProjectionSupport

  @doc """
  Nested object projection intended for API-style consumers.
  """
  def api do
    ProjectionSupport.object_projection(
      :payment_api,
      CanonicalPaymentContract,
      [
        :source_id,
        :source_system,
        :connection_id,
        :amount,
        :currency,
        :status,
        :customer_id,
        :invoice_id,
        :payment_method,
        :payment_method_type,
        :payment_method_details,
        :reference_number,
        :memo,
        :deposit_to_account_id,
        :deposit_to_account_code,
        :fees,
        :net_amount,
        :exchange_rate,
        :occurred_at,
        :settled_at,
        :allocations,
        :dimensions,
        :metadata
      ],
      casing: :snake_case
    )
  end

  @doc """
  Flat projection for payment list metadata consumers.
  """
  def list_view do
    ProjectionSupport.object_projection(
      :payment_list_view,
      CanonicalPaymentContract,
      [
        :occurred_at,
        :source_id,
        :customer_id,
        :payment_method,
        :payment_method_type,
        :amount,
        :currency,
        :status,
        :source_system,
        :reference_number
      ],
      rename: %{
        occurred_at: :payment_date,
        source_id: :payment_number,
        customer_id: :customer
      }
    )
  end

  @doc """
  Nested input projection for payment API create flows.
  """
  def create_input do
    ProjectionSupport.object_projection(
      :payment_create_input,
      CanonicalPaymentContract,
      [
        :source_id,
        :currency,
        :amount,
        :status,
        :customer_id,
        :invoice_id,
        :payment_method,
        :payment_method_type,
        :payment_method_details,
        :reference_number,
        :memo,
        :deposit_to_account_id,
        :deposit_to_account_code,
        :fees,
        :net_amount,
        :exchange_rate,
        :occurred_at,
        :settled_at,
        :allocations,
        :dimensions,
        :metadata
      ],
      rename: %{
        source_id: :payment_id
      }
    )
  end

  @doc """
  JSON Schema for payment create inputs.

  `payment_id` is omitted from `required` because create flows generate one when
  callers do not provide it.
  """
  def create_input_schema do
    ProjectionSupport.create_input_json_schema(
      create_input(),
      drop_required: ["payment_id"]
    )
  end
end
