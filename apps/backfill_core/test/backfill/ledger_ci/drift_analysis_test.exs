# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.LedgerCI.DriftAnalysisTest do
  use ExUnit.Case, async: true

  alias Backfill.LedgerCI.{CanonicalJSON, DriftAnalysis}

  @tenant_id "10000000-0000-0000-0000-000000000001"
  @version_id "20000000-0000-0000-0000-000000000001"
  @hash_a String.duplicate("a", 64)
  @hash_b String.duplicate("b", 64)

  test "writes a downloadable normal artifact and emits completion telemetry" do
    handler_id = "drift-analysis-#{System.unique_integer([:positive])}"

    :ok =
      :telemetry.attach(
        handler_id,
        [:backfill, :ledger_ci, :drift_report, :stop],
        fn event, measurements, metadata, test_pid ->
          send(test_pid, {:telemetry, event, measurements, metadata})
        end,
        self()
      )

    on_exit(fn -> :telemetry.detach(handler_id) end)

    path =
      Path.join(System.tmp_dir!(), "ledgerci-drift-#{System.unique_integer([:positive])}.json")

    on_exit(fn -> File.rm(path) end)

    collector = fn @tenant_id, [@version_id] -> {:ok, [explained_item()]} end

    assert {:ok, artifact} =
             DriftAnalysis.write_report(@tenant_id, [@version_id], path, collector: collector)

    assert artifact.status == :reported
    assert artifact.path == path
    assert artifact.content_type == "application/json"
    assert {:ok, %{"status" => "reported"}} = path |> File.read!() |> Jason.decode()

    assert_receive {:telemetry, [:backfill, :ledger_ci, :drift_report, :stop],
                    %{duration: duration, version_count: 1, alarm_count: 0},
                    %{status: :reported, tenant_id: @tenant_id}}

    assert is_integer(duration) and duration >= 0
  end

  test "unexplained drift remains a downloadable alarm instead of becoming a gate" do
    manifest = manifest("same")

    collector = fn _tenant_id, _version_ids ->
      {:ok,
       [
         explained_item()
         |> Map.put(:actual_manifest, manifest)
         |> Map.put(:replay_manifest, manifest)
       ]}
    end

    assert {:ok, artifact} =
             DriftAnalysis.run(@tenant_id, [@version_id], collector: collector)

    assert artifact.status == :alarm
    assert {:ok, %{"status" => "alarm", "alarms" => [_alarm]}} = Jason.decode(artifact.body)
  end

  defp explained_item do
    %{
      document_id: "30000000-0000-0000-0000-000000000001",
      document_version_id: @version_id,
      policy_id: "40000000-0000-0000-0000-000000000001",
      actual_manifest: manifest("before"),
      replay_manifest: manifest("after"),
      actual_semantic_hash: @hash_a,
      replay_semantic_hash: @hash_b,
      line_diff: %{"lines_added" => [], "lines_removed" => [], "lines_changed" => []}
    }
  end

  defp manifest(value) do
    config_hash = digest("config-#{value}")
    code_hash = digest("code")
    clock_hash = digest("clock")

    %{
      schema_version: 1,
      config_hash: config_hash,
      code_hash: code_hash,
      clock_hash: clock_hash,
      composite_hash:
        CanonicalJSON.sha256(%{
          "schema_version" => 1,
          "config_hash" => config_hash,
          "code_hash" => code_hash,
          "clock_hash" => clock_hash
        })
    }
  end

  defp digest(value), do: :crypto.hash(:sha256, value) |> Base.encode16(case: :lower)
end
