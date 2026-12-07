# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.Surface.CustomerProjectionData do
  @moduledoc """
  Builds projection input maps from persisted customer resources.
  """

  alias Backfill.Contracts.Surface.CustomerProjectionMetadata

  def from_document(document) do
    %{
      "id" => Map.get(document, :id),
      "customer_id" => Map.get(document, :source_id),
      "name" => Map.get(document, :name),
      "email" => Map.get(document, :email),
      "company_name" => Map.get(document, :company_name),
      "phone" => Map.get(document, :phone),
      "currency" => Map.get(document, :currency),
      "credit_limit" => Map.get(document, :credit_limit),
      "sales_rep_id" => Map.get(document, :sales_rep_id),
      "price_level_id" => Map.get(document, :price_level_id),
      "category_ids" => Map.get(document, :category_ids),
      "source_system" => Map.get(document, :source_system)
    }
  end

  def list_row(document) do
    document
    |> from_document()
    |> CustomerProjectionMetadata.serialize_row()
  end
end
