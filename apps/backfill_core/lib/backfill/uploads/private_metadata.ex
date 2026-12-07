# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Uploads.PrivateMetadata do
  @moduledoc false
  use Ash.Policy.SimpleCheck

  def describe(_opts), do: "private upload ownership cannot be forged or removed"

  def match?(actor, %{changeset: changeset}, _opts) do
    before = changeset.data.meta || %{}
    after_meta = Ash.Changeset.get_attribute(changeset, :meta) || %{}

    case {before, after_meta, actor} do
      {%{"purpose" => "assistant"}, %{"purpose" => "assistant"}, _} ->
        after_meta["user_id"] == before["user_id"]

      {%{"purpose" => "assistant"}, _, _} ->
        false

      {_, %{"purpose" => "assistant", "user_id" => user_id}, %{user: %{id: user_id}}}
      when is_binary(user_id) ->
        true

      {_, %{"purpose" => "assistant"}, _} ->
        false

      _ ->
        true
    end
  end
end
