# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.Surface.AccountProjectionData do
  @moduledoc """
  Builds projection input maps from persisted account resources.
  """

  alias Backfill.Contracts.Surface.AccountProjectionMetadata

  def from_document(document) do
    %{
      "id" => Map.get(document, :id),
      "account_id" => Map.get(document, :source_id),
      "name" => Map.get(document, :name),
      "code" => Map.get(document, :code),
      "type" => Map.get(document, :type),
      "sub_type" => Map.get(document, :sub_type),
      "slot" => Map.get(document, :slot),
      "description" => Map.get(document, :description),
      "active" => Map.get(document, :active),
      "parent_name" => Map.get(document, :parent_name),
      "source_system" => Map.get(document, :source_system)
    }
  end

  def list_row(document) do
    document
    |> from_document()
    |> AccountProjectionMetadata.serialize_row()
  end
end
