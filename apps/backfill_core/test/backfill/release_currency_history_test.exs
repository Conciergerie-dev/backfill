# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.ReleaseCurrencyHistoryTest do
  use Backfill.DataCase, async: false

  import ExUnit.CaptureIO

  alias Backfill.Release

  import Backfill.TenantsFixtures

  @env_vars ~w(
    BACKFILL_CURRENCY_HISTORY_TENANT_ID
    BACKFILL_CURRENCY_HISTORY_EXPECTED_PLAN_DIGEST
    BACKFILL_CURRENCY_HISTORY_EXPECTED_RELEASE_DIGEST
    BACKFILL_CURRENCY_HISTORY_ATTESTED_CURRENCY
    BACKFILL_CURRENCY_HISTORY_EXPECTED_ATTESTABLE_COUNT
    BACKFILL_CURRENCY_HISTORY_ATTESTATION_REF
    BACKFILL_RELEASE_DIGEST
  )

  setup do
    previous = Map.new(@env_vars, &{&1, System.get_env(&1)})

    on_exit(fn ->
      Enum.each(previous, fn
        {name, nil} -> System.delete_env(name)
        {name, value} -> System.put_env(name, value)
      end)
    end)

    tenant = tenant_fixture(%{functional_currency: "USD"})
    System.put_env("BACKFILL_CURRENCY_HISTORY_TENANT_ID", tenant.id)
    System.put_env("BACKFILL_RELEASE_DIGEST", "sha256:test-release")

    %{tenant: tenant}
  end

  test "release plan and classify surfaces emit digest-bound canonical JSON" do
    plan =
      capture_io(fn ->
        report = Release.currency_history_plan()
        send(self(), {:plan, report})
      end)
      |> Jason.decode!()

    assert_receive {:plan, report}
    assert plan["tenant_id"] == report.tenant_id
    assert plan["release_digest"] == "sha256:test-release"
    assert plan["target_count"] == 0

    System.put_env("BACKFILL_CURRENCY_HISTORY_EXPECTED_PLAN_DIGEST", plan["target_digest"])
    System.put_env("BACKFILL_CURRENCY_HISTORY_EXPECTED_RELEASE_DIGEST", plan["release_digest"])

    result =
      capture_io(fn ->
        report = Release.currency_history_classify()
        send(self(), {:result, report})
      end)
      |> Jason.decode!()

    assert_receive {:result, report}
    assert result["plan_digest"] == report.plan_digest
    assert result["release_digest"] == "sha256:test-release"
    assert result["unresolved"] == 0
  end

  test "release apply requires the retained plan digest" do
    System.put_env("BACKFILL_CURRENCY_HISTORY_EXPECTED_RELEASE_DIGEST", "sha256:test-release")
    System.delete_env("BACKFILL_CURRENCY_HISTORY_EXPECTED_PLAN_DIGEST")

    assert_raise System.EnvError, fn ->
      capture_io(&Release.currency_history_classify/0)
    end
  end

  test "release apply refuses a plan produced by another image" do
    System.put_env("BACKFILL_CURRENCY_HISTORY_EXPECTED_RELEASE_DIGEST", "sha256:older-release")
    System.put_env("BACKFILL_CURRENCY_HISTORY_EXPECTED_PLAN_DIGEST", "sha256:any-plan")

    assert_raise ArgumentError, ~r/release digest changed/, fn ->
      capture_io(&Release.currency_history_classify/0)
    end
  end
end
