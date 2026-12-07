# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Attachments.StorageKey do
  @moduledoc "Validates attachment keys against a trusted tenant and record identity."

  @spec belongs_to_tenant?(term(), term()) :: boolean()
  def belongs_to_tenant?(key, tenant_id) when is_binary(key) and is_binary(tenant_id) do
    case safe_parts(key) do
      ["attachments", ^tenant_id, _document_id, _filename] -> true
      ["attachments", ^tenant_id, _record_type, _record_id, _attachment_id, _filename] -> true
      _ -> false
    end
  end

  def belongs_to_tenant?(_key, _tenant_id), do: false

  @spec belongs_to_record?(term(), term(), term(), term()) :: boolean()
  def belongs_to_record?(key, tenant_id, record_type, record_id)
      when is_binary(key) and is_binary(tenant_id) and is_binary(record_type) and
             is_binary(record_id) do
    case safe_parts(key) do
      ["attachments", ^tenant_id, ^record_id, _filename] -> true
      ["attachments", ^tenant_id, ^record_type, ^record_id, _attachment_id, _filename] -> true
      _ -> false
    end
  end

  def belongs_to_record?(_key, _tenant_id, _record_type, _record_id), do: false

  defp safe_parts(key) do
    parts = String.split(key, "/")

    if Enum.all?(parts, &(&1 not in ["", ".", ".."])) and
         not String.contains?(key, ["\\", <<0>>]) do
      parts
    end
  end
end
