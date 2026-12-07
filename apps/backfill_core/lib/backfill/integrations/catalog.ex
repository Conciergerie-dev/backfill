# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Integrations.Catalog do
  @moduledoc "Connector discovery from explicitly registered native release dependencies."
  alias Backfill.Connectors.Registry

  def list_connectors do
    case Registry.configured() do
      {:ok, registrations} ->
        registrations
        |> Map.values()
        |> Enum.map(fn registration ->
          descriptor = registration.descriptor

          %{
            key: descriptor.key,
            name: descriptor.name,
            description: "Import #{descriptor.name} records into Backfill.",
            category: :inbound,
            capabilities:
              if(descriptor.auth == :api_token, do: [:inbound, :api_key], else: [:inbound]),
            status: :available,
            recommended_for: [:all],
            auth_type: if(descriptor.auth == :api_token, do: "API token", else: "No credentials"),
            setup_time: "A few minutes",
            documentation_url: nil,
            implemented: true,
            runtime: :native
          }
        end)
        |> Enum.sort_by(& &1.name)

      {:error, _reason} ->
        []
    end
  end

  def list_available_connectors, do: list_connectors()
  def get_connector(key), do: Enum.find(list_connectors(), &(&1.key == to_string(key)))
  def list_by_category(category), do: Enum.filter(list_connectors(), &(&1.category == category))
  def list_by_status(status), do: Enum.filter(list_connectors(), &(&1.status == status))
  def recommended_for(_use_case), do: list_connectors()

  def search(query) do
    query = String.downcase(query)

    Enum.filter(
      list_connectors(),
      &String.contains?(String.downcase(&1.name <> " " <> &1.description), query)
    )
  end

  def counts_by_category(connectors \\ list_connectors()),
    do:
      Enum.reduce(
        connectors,
        %{inbound: 0, outbound: 0, accounting: 0},
        &Map.update!(&2, &1.category, fn count -> count + 1 end)
      )
end
