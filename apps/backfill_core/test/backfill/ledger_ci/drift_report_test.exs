# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.LedgerCI.DriftReportTest do
  use ExUnit.Case, async: true

  alias Backfill.LedgerCI.{CanonicalJSON, Comparator, DriftClassifier, DriftReport, LedgerState}

  @hash_a String.duplicate("a", 64)
  @hash_b String.duplicate("b", 64)

  test "a missing actual manifest is legacy drift" do
    line_diff = comparator_line_diff()
    item = drift_item(actual_manifest: nil, line_diff: line_diff)

    assert {:ok, classification} = DriftClassifier.classify(item)
    assert classification.classification == :legacy
    assert classification.output_changed
    assert classification.line_diff == line_diff

    assert {:ok, report} = DriftReport.build([item])
    assert report.status == :reported
    assert report.summary == %{total: 1, legacy: 1, explained: 0, no_drift: 0}
    assert report.report_hash == CanonicalJSON.sha256(Map.delete(report, :report_hash))
  end

  test "pre-manifest output without semantic divergence is no drift" do
    item =
      drift_item(
        actual_manifest: nil,
        replay_semantic_hash: @hash_a,
        line_diff: comparator_line_diff()
      )

    assert {:ok, classification} = DriftClassifier.classify(item)
    assert classification.classification == :no_drift
    refute Map.has_key?(classification, :line_diff)
  end

  test "manifest-backed output drift is explained only by tracked component changes" do
    actual = manifest(config: "1")
    replay = manifest(config: "2", code: "3")
    line_diff = comparator_line_diff()
    item = drift_item(actual_manifest: actual, replay_manifest: replay, line_diff: line_diff)

    assert {:ok, classification} = DriftClassifier.classify(item)
    assert classification.classification == :explained
    assert classification.changed_components == [:config, :code]
    assert classification.line_diff == line_diff
  end

  test "different manifests with identical output are not reported as explained drift" do
    item =
      drift_item(
        actual_manifest: manifest(config: "1"),
        replay_manifest: manifest(config: "2"),
        replay_semantic_hash: @hash_a
      )

    assert {:ok, classification} = DriftClassifier.classify(item)
    assert classification.classification == :no_drift
    assert classification.changed_components == [:config]
  end

  test "same-manifest output divergence is an alarm and prevents a normal report" do
    manifest = manifest()

    item =
      drift_item(
        actual_manifest: manifest,
        replay_manifest: manifest,
        line_diff: comparator_line_diff()
      )

    assert {:error, alarm} = DriftClassifier.classify(item)
    assert alarm.code == :unexplained_drift
    assert alarm.severity == :alarm

    assert {:error, report} = DriftReport.build([item])
    assert report.status == :alarm
    assert report.report_hash == nil
    assert [%{code: :unexplained_drift}] = report.alarms
    refute Map.has_key?(hd(report.alarms), :line_diff)
  end

  test "emits value-free telemetry for same-manifest drift alarms" do
    handler_id = "drift-report-test-#{System.unique_integer([:positive])}"

    :ok =
      :telemetry.attach(
        handler_id,
        [:backfill, :ledger_ci, :drift, :alarm],
        fn event, measurements, metadata, test_pid ->
          send(test_pid, {:drift_alarm, event, measurements, metadata})
        end,
        self()
      )

    on_exit(fn -> :telemetry.detach(handler_id) end)

    current_manifest = manifest()

    assert {:error, _report} =
             DriftReport.build([
               drift_item(
                 actual_manifest: current_manifest,
                 replay_manifest: current_manifest,
                 line_diff: comparator_line_diff()
               )
             ])

    assert_receive {:drift_alarm, [:backfill, :ledger_ci, :drift, :alarm], %{count: 1},
                    %{alarm_codes: ["unexplained_drift"]}}
  end

  test "a missing or broken replay manifest is an alarm, including for legacy output" do
    missing = drift_item(actual_manifest: nil, replay_manifest: nil)
    broken = drift_item(replay_manifest: %{schema_version: 1, composite_hash: @hash_a})

    assert {:error, %{code: :missing_manifest, side: :replay}} =
             DriftClassifier.classify(missing)

    assert {:error, %{code: :broken_manifest, side: :replay}} =
             DriftClassifier.classify(broken)

    assert {:error, report} = DriftReport.build([missing, broken])

    assert Enum.map(report.alarms, & &1.code) |> Enum.sort() == [
             :broken_manifest,
             :missing_manifest
           ]
  end

  test "a present but broken actual manifest is an alarm rather than legacy drift" do
    item = drift_item(actual_manifest: %{"composite_hash" => @hash_a})

    assert {:error, %{code: :broken_manifest, side: :actual}} =
             DriftClassifier.classify(item)
  end

  test "schema-only manifest changes cannot explain output drift" do
    item =
      drift_item(
        actual_manifest: manifest(schema_version: 1),
        replay_manifest: manifest(schema_version: 2)
      )

    assert {:error, alarm} = DriftClassifier.classify(item)
    assert alarm.code == :unexplained_manifest_change
  end

  test "normal report order and content hash do not depend on input order" do
    legacy = drift_item(document_id: "document-2", actual_manifest: nil)

    explained =
      drift_item(
        document_id: "document-1",
        actual_manifest: manifest(config: "1"),
        replay_manifest: manifest(config: "2")
      )

    assert {:ok, first} = DriftReport.build([legacy, explained])
    assert {:ok, second} = DriftReport.build([explained, legacy])
    assert first == second
  end

  test "renders deterministic downloadable JSON for normal reports and alarm bundles" do
    legacy = drift_item(document_id: "document-2", actual_manifest: nil)

    explained =
      drift_item(
        document_id: "document-1",
        actual_manifest: manifest(config: "1"),
        replay_manifest: manifest(config: "2"),
        line_diff: comparator_line_diff()
      )

    first = DriftReport.render_download([legacy, explained])
    second = DriftReport.render_download([explained, legacy])

    assert first == second
    assert first.content_type == "application/json"
    assert first.filename =~ ~r/^ledgerci-drift-[0-9a-f]{64}\.json$/
    assert first.content_hash =~ ~r/^sha256:[0-9a-f]{64}$/
    assert {:ok, %{"status" => "reported"}} = Jason.decode(first.body)

    current_manifest = manifest()

    alarm_download =
      DriftReport.render_download([
        drift_item(actual_manifest: current_manifest, replay_manifest: current_manifest)
      ])

    assert alarm_download.status == :alarm

    assert {:ok, %{"status" => "alarm", "alarms" => [_alarm]}} =
             Jason.decode(alarm_download.body)
  end

  test "rejects a non-map line diff before it can enter a report" do
    assert {:error, %{code: :invalid_line_diff}} =
             drift_item(line_diff: ["not", "a", "comparator", "diff"])
             |> DriftClassifier.classify()
  end

  defp drift_item(overrides) do
    defaults = %{
      document_id: "document-1",
      document_version_id: "version-1",
      policy_id: "policy-1",
      actual_manifest: manifest(),
      replay_manifest: manifest(config: "2"),
      actual_semantic_hash: @hash_a,
      replay_semantic_hash: @hash_b
    }

    Enum.reduce(overrides, defaults, fn {key, value}, item -> Map.put(item, key, value) end)
  end

  defp manifest(opts \\ []) do
    schema_version = Keyword.get(opts, :schema_version, 1)
    config_hash = component_hash("config-#{Keyword.get(opts, :config, "1")}")
    code_hash = component_hash("code-#{Keyword.get(opts, :code, "1")}")
    clock_hash = component_hash("clock-#{Keyword.get(opts, :clock, "1")}")

    composite_hash =
      CanonicalJSON.sha256(%{
        "schema_version" => schema_version,
        "config_hash" => config_hash,
        "code_hash" => code_hash,
        "clock_hash" => clock_hash
      })

    %{
      schema_version: schema_version,
      config_hash: config_hash,
      code_hash: code_hash,
      clock_hash: clock_hash,
      composite_hash: composite_hash
    }
  end

  defp component_hash(value), do: :crypto.hash(:sha256, value) |> Base.encode16(case: :lower)

  defp comparator_line_diff do
    base_entry = semantic_entry("10.00")
    candidate_entry = semantic_entry("12.00")

    accounts = %{
      "40000000-0000-0000-0000-000000000001" => %{
        type: :asset,
        sub_type: "cash",
        cash_flow_classification: "operating"
      }
    }

    base = LedgerState.new(financial_entries: [base_entry], accounts: accounts)
    candidate = LedgerState.new(financial_entries: [candidate_entry], accounts: accounts)

    base
    |> Comparator.compare(candidate)
    |> Map.fetch!(:financial)
    |> Map.take([:lines_added, :lines_removed, :lines_changed])
  end

  defp semantic_entry(amount) do
    %{
      lineage: %{
        document_id: "10000000-0000-0000-0000-000000000001",
        document_version_id: "20000000-0000-0000-0000-000000000001",
        policy_id: "30000000-0000-0000-0000-000000000001"
      },
      effective_date: ~D[2026-07-18],
      posting_period: "2026-07",
      functional_currency: "USD",
      primary_transaction_currency: "USD",
      lines: [
        %{
          account_id: "40000000-0000-0000-0000-000000000001",
          direction: :debit,
          amount: amount,
          functional_currency: "USD",
          functional_debit_amount: amount,
          functional_credit_amount: "0",
          source_line_id: "source-line-1"
        }
      ]
    }
  end
end
