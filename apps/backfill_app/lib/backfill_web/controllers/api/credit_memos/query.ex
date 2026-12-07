# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Api.CreditMemos.Query do
  @moduledoc false

  import Ash.Query

  alias Backfill.Contracts.Canonical.CreditMemoStatus
  alias Backfill.Resources.Finance.CreditMemo
  alias BackfillWeb.Api.ListFilters

  @approval_statuses %{
    "approved" => :approved,
    "draft" => :draft,
    "pending_approval" => :pending_approval,
    "rejected" => :rejected,
    "void" => :void
  }

  @display_approval_statuses Map.new(
                               CreditMemoStatus.approval_filter_values(),
                               &{&1, CreditMemoStatus.parse_approval_status(&1)}
                             )
  @display_application_statuses Map.new(
                                  CreditMemoStatus.application_filter_values(),
                                  &{&1, CreditMemoStatus.parse_application_status(&1)}
                                )

  def build_index_query(params, %{limit: limit, offset: offset}) do
    base =
      CreditMemo
      |> sort(inserted_at: :desc)
      |> offset(offset)
      |> limit(limit)

    with {:ok, query} <-
           ListFilters.apply_enum_choice(
             base,
             params["status"],
             [
               approval_status: @display_approval_statuses,
               application_status: @display_application_statuses
             ],
             "status"
           ) do
      ListFilters.apply_enum(
        query,
        :approval_status,
        params["approval_status"],
        @approval_statuses,
        "approval_status"
      )
    end
  end

  def load_relationships(query) do
    load(query, :document_lines)
  end
end
