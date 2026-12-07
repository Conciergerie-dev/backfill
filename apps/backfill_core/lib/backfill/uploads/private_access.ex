# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Uploads.PrivateAccess do
  @moduledoc "Owner isolation for private assistant uploads, in addition to tenant permissions."
  use Ash.Policy.FilterCheck

  def describe(_opts), do: "private assistant uploads belong to the authenticated user"

  def filter(%{user: %{id: user_id}}, _context, _opts) do
    expr(
      is_nil(meta["purpose"]) or meta["purpose"] != "assistant" or
        meta["user_id"] == ^user_id
    )
  end

  def filter(_, _, _) do
    expr(is_nil(meta["purpose"]) or meta["purpose"] != "assistant")
  end

  def private?(%{meta: %{"purpose" => "assistant"}}), do: true
  def private?(_), do: false
end
