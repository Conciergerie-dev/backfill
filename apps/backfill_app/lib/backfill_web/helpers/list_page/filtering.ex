# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Helpers.ListPage.Filtering do
  @moduledoc """
  Shared filter primitives for list views.

  Provides status, source, and date-range filter helpers that are identical
  across every entity list page.
  """

  alias Backfill.Documents.ListFilters

  defdelegate filter_status(query, value), to: ListFilters
  defdelegate filter_source(query, value), to: ListFilters
  defdelegate filter_date_range(query, field, from, to), to: ListFilters
  defdelegate filter_datetime_range(query, field, from, to), to: ListFilters
end
