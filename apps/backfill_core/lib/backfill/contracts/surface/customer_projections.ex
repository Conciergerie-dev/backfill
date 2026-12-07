# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.Surface.CustomerProjections do
  @moduledoc """
  Projection specs derived from the customer contract for list and dataset surfaces.
  """

  alias Backfill.Contracts.Surface.Customer, as: CustomerContract
  alias Backfill.Contracts.ProjectionSupport

  def list_view do
    ProjectionSupport.object_projection(
      :customer_list_view,
      CustomerContract,
      [
        :customer_id,
        :name,
        :email,
        :company_name,
        :phone,
        :currency,
        :credit_limit,
        :sales_rep_id,
        :price_level_id,
        :category_ids,
        :source_system
      ]
    )
  end
end
