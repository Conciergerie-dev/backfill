# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.Surface.VendorCreditProjections do
  @moduledoc """
  Projection specs derived from the vendor credit surface contract.
  """

  alias Backfill.Contracts.ProjectionSupport
  alias Backfill.Contracts.Surface.VendorCredit, as: VendorCreditContract

  @api_fields [
    :credit_id,
    :document_number,
    :vendor_id,
    :vendor_name,
    :approval_status,
    :application_status,
    :currency,
    :total_amount,
    :amount_remaining,
    :document_date,
    :effective_date,
    :credit_date,
    :description,
    :source_system,
    :lines,
    :metadata
  ]

  @create_input_fields Enum.reject(
                         @api_fields,
                         &(&1 in [
                             :credit_id,
                             :approval_status,
                             :application_status,
                             :amount_remaining,
                             :source_system,
                             :lines
                           ])
                       )

  def api do
    ProjectionSupport.object_projection(
      :vendor_credit_api,
      VendorCreditContract,
      @api_fields,
      casing: :snake_case
    )
  end

  def list_view do
    ProjectionSupport.object_projection(
      :vendor_credit_list_view,
      VendorCreditContract,
      [
        :credit_id,
        :document_number,
        :vendor_name,
        :approval_status,
        :application_status,
        :currency,
        :total_amount,
        :amount_remaining,
        :credit_date,
        :source_system
      ]
    )
  end

  def create_input do
    ProjectionSupport.object_projection(
      :vendor_credit_create_input,
      VendorCreditContract,
      @create_input_fields
    )
  end

  def create_input_schema do
    ProjectionSupport.create_input_json_schema(
      create_input(),
      drop_required: ["credit_id"]
    )
  end
end
