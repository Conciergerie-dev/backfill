# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Harness.Rules.ObanArgsAtomKeysTest do
  use ExUnit.Case, async: true

  alias Backfill.Harness.Rules.ObanArgsAtomKeys

  @worker_path "apps/backfill_core/lib/backfill/workers/sync_worker.ex"
  @non_worker_path "apps/backfill_core/lib/backfill/services/sync.ex"

  describe "check/2" do
    test "flags single-line atom key in args pattern" do
      contents = """
      defmodule SyncWorker do
        use Oban.Worker, queue: :default

        def perform(%Oban.Job{args: %{tenant_id: tid, account_id: aid}}) do
          sync(tid, aid)
        end
      end
      """

      findings = ObanArgsAtomKeys.check(@worker_path, contents)

      assert length(findings) == 1
      assert hd(findings).rule == "BF012"
      assert hd(findings).severity == :error
      assert hd(findings).message =~ "Atom-key"
    end

    test "flags dot access on args" do
      contents = """
      defmodule SyncWorker do
        use Oban.Worker, queue: :default

        def perform(%Oban.Job{} = job) do
          sync(job.args.tenant_id)
        end
      end
      """

      findings = ObanArgsAtomKeys.check(@worker_path, contents)

      assert length(findings) == 1
      assert hd(findings).message =~ "Dot access"
    end

    test "flags single atom key args: %{id: id}" do
      contents = """
      defmodule SyncWorker do
        use Oban.Worker, queue: :default

        def perform(%Oban.Job{args: %{id: id}}) do
          process(id)
        end
      end
      """

      findings = ObanArgsAtomKeys.check(@worker_path, contents)
      assert length(findings) == 1
    end

    test "passes with string keys" do
      contents = """
      defmodule SyncWorker do
        use Oban.Worker, queue: :default

        def perform(%Oban.Job{args: %{"tenant_id" => tid}}) do
          sync(tid)
        end
      end
      """

      findings = ObanArgsAtomKeys.check(@worker_path, contents)
      assert findings == []
    end

    test "passes with bracket access" do
      contents = """
      defmodule SyncWorker do
        use Oban.Worker, queue: :default

        def perform(%Oban.Job{} = job) do
          tid = job.args["tenant_id"]
          sync(tid)
        end
      end
      """

      findings = ObanArgsAtomKeys.check(@worker_path, contents)
      assert findings == []
    end

    test "passes for non-Oban module" do
      contents = """
      defmodule NotAWorker do
        def perform(%{args: %{tenant_id: tid}}) do
          sync(tid)
        end
      end
      """

      findings = ObanArgsAtomKeys.check(@non_worker_path, contents)
      assert findings == []
    end

    test "passes when atom-key map is not in args context" do
      contents = """
      defmodule SyncWorker do
        use Oban.Worker, queue: :default

        def perform(%Oban.Job{args: %{"tenant_id" => tid}}) do
          config = %{timeout: 5000}
          sync(tid, config)
        end
      end
      """

      findings = ObanArgsAtomKeys.check(@worker_path, contents)
      assert findings == []
    end

    test "skips comment lines" do
      contents = """
      defmodule SyncWorker do
        use Oban.Worker, queue: :default

        def perform(%Oban.Job{args: %{"tenant_id" => tid}}) do
          # args.tenant_id would be wrong
          sync(tid)
        end
      end
      """

      findings = ObanArgsAtomKeys.check(@worker_path, contents)
      assert findings == []
    end

    test "does not flag atom-key maps in non-perform functions" do
      contents = """
      defmodule SyncWorker do
        use Oban.Worker, queue: :default

        def perform(%Oban.Job{args: %{"tenant_id" => tid}}) do
          sync(tid)
        end

        defp parse_job(%{args: %{id: id}}), do: id
      end
      """

      findings = ObanArgsAtomKeys.check(@worker_path, contents)
      assert findings == []
    end

    test "passes multi-line string-key pattern" do
      contents = """
      defmodule SyncWorker do
        use Oban.Worker, queue: :default

        def perform(%Oban.Job{
              args: %{
                "tenant_id" => tid,
                "account_id" => aid
              }
            }) do
          sync(tid, aid)
        end
      end
      """

      findings = ObanArgsAtomKeys.check(@worker_path, contents)
      assert findings == []
    end
  end
end
