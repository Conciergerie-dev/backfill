# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Api.VendorCredits.Query do
  @moduledoc false

  import Ash.Query

  alias Backfill.Contracts.Surface.VendorCreditStatus
  alias Backfill.Resources.Finance.VendorCredit
  alias BackfillWeb.Api.ListFilters

  @approval_values %{
    "approved" => :approved,
    "draft" => :draft,
    "pending_approval" => :pending_approval,
    "rejected" => :rejected,
    "void" => :void
  }

  @application_values %{
    "open" => :open,
    "partially_applied" => :partially_applied,
    "applied" => :applied
  }
  @display_approval_values Map.new(
                             VendorCreditStatus.approval_filter_values(),
                             &{&1, VendorCreditStatus.parse_approval_status(&1)}
                           )
  @display_application_values Map.new(
                                VendorCreditStatus.application_filter_values(),
                                &{&1, VendorCreditStatus.parse_application_status(&1)}
                              )

  def build_index_query(params, %{limit: limit, offset: offset}) do
    base =
      VendorCredit
      |> load([:vendor, :document_lines])
      |> maybe_filter_vendor(params["vendor_id"])
      |> sort(document_date: :desc)
      |> offset(offset)
      |> limit(limit)

    with {:ok, query} <-
           ListFilters.apply_enum_choice(
             base,
             params["status"],
             [
               approval_status: @display_approval_values,
               application_status: @display_application_values
             ],
             "status"
           ),
         {:ok, query} <-
           ListFilters.apply_enum(
             query,
             :approval_status,
             params["approval_status"],
             @approval_values,
             "approval_status"
           ),
         {:ok, query} <-
           ListFilters.apply_enum(
             query,
             :application_status,
             params["application_status"],
             @application_values,
             "application_status"
           ) do
      ListFilters.apply_date_range(
        query,
        :document_date,
        params["start_date"],
        params["end_date"]
      )
    end
  end

  def load_relationships(query), do: load(query, [:vendor, :document_lines])

  defp maybe_filter_vendor(query, nil), do: query
  defp maybe_filter_vendor(query, ""), do: query
  defp maybe_filter_vendor(query, vendor_id), do: filter(query, vendor_id == ^vendor_id)
end
