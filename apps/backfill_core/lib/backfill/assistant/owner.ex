# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Assistant.Owner do
  @moduledoc false
  use Ash.Policy.FilterCheck

  def describe(_opts), do: "conversation data belongs to the authenticated user"
  def filter(%{user: %{id: id}}, _context, _opts), do: expr(user_id == ^id)
  def filter(_, _, _), do: expr(false)
end
