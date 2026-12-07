# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.Surface.VendorProjections do
  @moduledoc """
  Projection specs derived from the vendor contract for list and dataset surfaces.
  """

  alias Backfill.Contracts.ProjectionSupport
  alias Backfill.Contracts.Surface.Vendor, as: VendorContract

  def list_view do
    ProjectionSupport.object_projection(
      :vendor_list_view,
      VendorContract,
      [
        :vendor_id,
        :name,
        :email,
        :company_name,
        :phone,
        :currency,
        :default_expense_account_id,
        :accounts_payable_account_id,
        :category_ids,
        :source_system
      ]
    )
  end
end
