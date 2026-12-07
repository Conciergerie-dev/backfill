# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Mix.Tasks.Backfill.TestCompany.VerifyTest do
  use ExUnit.Case, async: false

  alias Mix.Tasks.Backfill.TestCompany.Verify, as: VerifyTask

  test "reports a missing scenario without treating the load error as a run result" do
    evidence_dir =
      Path.join(System.tmp_dir!(), "missing-scenario-#{System.unique_integer([:positive])}")

    error =
      assert_raise Mix.Error, fn ->
        VerifyTask.run(["nonexistent_scenario", "--evidence", evidence_dir])
      end

    assert Exception.message(error) =~ "scenario verification failed: {:not_found,"
  end
end
