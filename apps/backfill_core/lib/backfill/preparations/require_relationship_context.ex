# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Preparations.RequireRelationshipContext do
  @moduledoc """
  Restricts an internal read action to relationship loads.

  Ash marks relationship reads with `query.context.accessing_from`. Direct
  callers do not get that context and are rejected.
  """
  use Ash.Resource.Preparation

  @impl true
  def prepare(query, _opts, _context) do
    Ash.Query.before_action(query, fn query ->
      case query.context[:accessing_from] do
        %{name: _name, source: _source} ->
          query

        _ ->
          Ash.Query.add_error(query,
            field: :action,
            message: "read_for_relationship is only available during relationship loads"
          )
      end
    end)
  end
end
