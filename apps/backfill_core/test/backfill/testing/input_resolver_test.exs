# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Testing.InputResolverTest do
  use ExUnit.Case, async: true

  alias Backfill.Testing.{InputResolver, RunContext, Scenario}

  test "resolves typed aliases, embedded run IDs, and nested values" do
    assert {:ok, scenario} = Scenario.load_id("service_company_usd")

    context =
      scenario
      |> RunContext.new(run_id: "run-123")
      |> Map.put(:tenant, %{id: "tenant-456"})
      |> RunContext.put_alias("connection", %{id: "connection-789", count: 2})

    assert InputResolver.resolve(
             %{
               "connection_id" => "${connection.id}",
               "count" => "${connection.count}",
               "source_id" => "invoice-${run.id}",
               "tenant" => "${tenant.id}"
             },
             context
           ) == %{
             "connection_id" => "connection-789",
             "count" => 2,
             "source_id" => "invoice-run-123",
             "tenant" => "tenant-456"
           }
  end

  test "rejects fixture traversal" do
    assert {:ok, scenario} = Scenario.load_id("service_company_usd")
    context = RunContext.new(scenario)

    assert_raise ArgumentError, ~r/escapes scenario directory/, fn ->
      InputResolver.resolve_step!(%{"fixture" => "../scenario.yml"}, context)
    end
  end
end
