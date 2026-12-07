# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.PolicyAssertions do
  @moduledoc """
  Test assertions for verifying policy execution is properly enqueued.

  Provides helpers to verify that RunPoliciesWorker jobs are correctly
  inserted for document versions, helping catch missing policy coverage.

  ## Usage

      use Backfill.DataCase
      import Backfill.PolicyAssertions

      test "invoice creates policy job" do
        # ... create invoice ...
        assert_policy_enqueued(version.id, tenant.id)
      end

  """

  import ExUnit.Assertions
  import Ecto.Query

  @doc """
  Asserts that a RunPoliciesWorker job exists for the given version.

  ## Parameters
  - `version_id` - UUID of the canonical version
  - `tenant_id` - UUID of the tenant

  ## Examples

      assert_policy_enqueued(version.id, tenant.id)

  """
  def assert_policy_enqueued(version_id, tenant_id) do
    version_id_str = to_string(version_id)
    tenant_id_str = to_string(tenant_id)

    jobs =
      Oban.Job
      |> where([j], j.worker == "Backfill.Workers.RunPoliciesWorker")
      |> where([j], fragment("? ->> 'version_id' = ?", j.args, ^version_id_str))
      |> where([j], fragment("? ->> 'tenant_id' = ?", j.args, ^tenant_id_str))
      |> Backfill.Repo.all()

    assert length(jobs) > 0,
           "Expected RunPoliciesWorker job for version #{version_id_str}, but none found"
  end

  @doc """
  Asserts that a RunPoliciesWorker job exists for the given document type.

  Useful when you don't have the version_id but want to verify a job was created.

  ## Parameters
  - `document_type` - String type of document (e.g., "invoice", "payment")
  - `tenant_id` - UUID of the tenant
  - `opts` - Optional keyword list:
    - `:count` - Expected number of jobs (default: at least 1)

  ## Examples

      assert_policy_enqueued_for_type("invoice", tenant.id)
      assert_policy_enqueued_for_type("payment", tenant.id, count: 2)

  """
  def assert_policy_enqueued_for_type(document_type, tenant_id, opts \\ []) do
    tenant_id_str = to_string(tenant_id)
    expected_count = Keyword.get(opts, :count)

    jobs =
      Oban.Job
      |> where([j], j.worker == "Backfill.Workers.RunPoliciesWorker")
      |> where([j], fragment("? ->> 'tenant_id' = ?", j.args, ^tenant_id_str))
      |> Backfill.Repo.all()
      |> Enum.filter(fn job ->
        # Load the version to check document_type
        version_id = job.args["version_id"]

        case Backfill.Domains.Document.get_canonical_document_version(version_id,
               tenant: tenant_id_str
             ) do
          {:ok, %{document_type: ^document_type}} -> true
          _ -> false
        end
      end)

    if expected_count do
      assert length(jobs) == expected_count,
             "Expected #{expected_count} RunPoliciesWorker job(s) for #{document_type}, found #{length(jobs)}"
    else
      assert length(jobs) > 0,
             "Expected RunPoliciesWorker job for #{document_type}, but none found"
    end
  end

  @doc """
  Refutes that any RunPoliciesWorker job exists for the given version.

  Useful for testing scenarios where policy execution should be skipped.

  ## Parameters
  - `version_id` - UUID of the canonical version

  ## Examples

      refute_policy_enqueued(version.id)

  """
  def refute_policy_enqueued(version_id) do
    version_id_str = to_string(version_id)

    jobs =
      Oban.Job
      |> where([j], j.worker == "Backfill.Workers.RunPoliciesWorker")
      |> where([j], fragment("? ->> 'version_id' = ?", j.args, ^version_id_str))
      |> Backfill.Repo.all()

    assert jobs == [],
           "Expected no RunPoliciesWorker job for version #{version_id_str}, but found #{length(jobs)}"
  end

  @doc """
  Returns all pending RunPoliciesWorker jobs for a tenant.

  Useful for debugging or for more complex assertions.

  ## Parameters
  - `tenant_id` - UUID of the tenant

  ## Returns
  List of Oban.Job structs
  """
  def pending_policy_jobs(tenant_id) do
    tenant_id_str = to_string(tenant_id)

    Oban.Job
    |> where([j], j.worker == "Backfill.Workers.RunPoliciesWorker")
    |> where([j], fragment("? ->> 'tenant_id' = ?", j.args, ^tenant_id_str))
    |> where([j], j.state in ["available", "scheduled", "executing"])
    |> Backfill.Repo.all()
  end
end
