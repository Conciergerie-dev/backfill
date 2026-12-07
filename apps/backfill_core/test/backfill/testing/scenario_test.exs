# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Testing.ScenarioTest do
  use ExUnit.Case, async: true

  alias Backfill.Testing.{Scenario, ScenarioRegistry}

  test "loads and validates the checked-in service company" do
    assert {:ok, scenario} = Scenario.load_id("service_company_usd")
    assert scenario.id == "service_company_usd"
    assert scenario.clock == ~U[2026-06-30 12:00:00Z]
    assert scenario.data["tenant"]["functional_currency"] == "USD"
    assert byte_size(scenario.hash) == 64
    assert scenario.tags == ["accounting.core", "currency.usd", "ui.smoke"]
  end

  test "hash is stable across map ordering" do
    left = %{"a" => 1, "b" => %{"c" => [1, 2]}}
    right = %{"b" => %{"c" => [1, 2]}, "a" => 1}

    assert Scenario.hash(left) == Scenario.hash(right)
  end

  test "rejects traversal-shaped scenario ids" do
    assert {:error, {:invalid_scenario_id, "../secret"}} = Scenario.load_id("../secret")
  end

  test "rejects unsupported step expectations" do
    assert {:ok, scenario} = Scenario.load_id("service_company_usd")
    [first_step | remaining_steps] = scenario.data["steps"]
    steps = [Map.put(first_step, "expect", "quarantined") | remaining_steps]
    path = Path.join(System.tmp_dir!(), "invalid-scenario-#{System.unique_integer()}.json")
    File.write!(path, Jason.encode!(Map.put(scenario.data, "steps", steps)))

    assert {:error, {:invalid_scenario, errors}} = Scenario.load(path)
    assert Enum.any?(errors, &(&1.path == "#/steps/0/expect"))
  end

  test "registry returns validated scenarios" do
    assert Enum.any?(ScenarioRegistry.list(), &(&1.id == "service_company_usd"))
  end
end
