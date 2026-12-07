# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.Surface.BillPaymentProjections do
  @moduledoc """
  Bill payment projection specs derived from the canonical bill payment contract.
  """

  alias Backfill.Contracts.Canonical.BillPayment, as: CanonicalBillPaymentContract
  alias Backfill.Contracts.ProjectionSupport

  @doc """
  Nested object projection intended for API-style consumers.
  """
  def api do
    ProjectionSupport.object_projection(
      :bill_payment_api,
      CanonicalBillPaymentContract,
      [
        :source_id,
        :source_system,
        :connection_id,
        :vendor_id,
        :bill_id,
        :payment_number,
        :amount,
        :currency,
        :payment_date,
        :payment_method,
        :payment_method_type,
        :payment_method_details,
        :status,
        :approval_status,
        :is_1099_eligible,
        :form_1099_type,
        :allocations,
        :metadata
      ],
      casing: :snake_case
    )
  end

  @doc """
  Flat projection for bill payment list and dataset consumers.
  """
  def list_view do
    ProjectionSupport.object_projection(
      :bill_payment_list_view,
      CanonicalBillPaymentContract,
      [
        :payment_date,
        :source_id,
        :payment_number,
        :vendor_id,
        :bill_id,
        :amount,
        :currency,
        :payment_method,
        :payment_method_type,
        :status,
        :approval_status,
        :source_system
      ],
      rename: %{
        source_id: :payment_id,
        vendor_id: :vendor
      }
    )
  end

  @doc """
  Nested input projection for bill payment API create flows.
  """
  def create_input do
    ProjectionSupport.object_projection(
      :bill_payment_create_input,
      CanonicalBillPaymentContract,
      [
        :source_id,
        :payment_number,
        :vendor_id,
        :bill_id,
        :amount,
        :currency,
        :payment_date,
        :payment_method,
        :payment_method_type,
        :payment_method_details,
        :status,
        :approval_status,
        :is_1099_eligible,
        :form_1099_type,
        :allocations,
        :metadata
      ],
      rename: %{
        source_id: :payment_id
      }
    )
  end

  @doc """
  JSON Schema for bill payment create inputs.

  `payment_id` and `status` are omitted from `required` because create flows
  generate an ID when missing and default status to `completed`.
  """
  def create_input_schema do
    ProjectionSupport.create_input_json_schema(
      create_input(),
      drop_required: ["payment_id", "status"]
    )
  end
end
