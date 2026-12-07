# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Policies.PaymentLifecycle do
  @moduledoc "Serializes payment policy effects against the current accepted payment version."

  import Ecto.Query

  alias Backfill.LedgerCI.SnapshotTransaction
  alias Backfill.Repo
  alias Backfill.Resources.CanonicalVersion
  alias Backfill.Resources.Finance.{BillPayment, Payment}

  @resources %{
    "payment" => Payment,
    "finance.payment" => Payment,
    "bill_payment" => BillPayment,
    "finance.bill_payment" => BillPayment
  }

  @doc "Whether a version belongs to either payment lifecycle."
  def payment?(version), do: Map.has_key?(@resources, version.document_type)

  @doc "Older imported payloads may omit status; explicit non-completed states never post."
  def completed?(%{payload: payload}) do
    Map.get(payload || %{}, "status") in [nil, "completed", :completed]
  end

  @doc "Fences queued and manual execution against newer versions and concurrent commands."
  def run_current(version, fun) when is_function(fun, 1) do
    case Map.fetch(@resources, version.document_type) do
      {:ok, resource} ->
        SnapshotTransaction.run(fn ->
          Repo.put_tenant(version.tenant_id)
          run_locked(resource, version, fun)
        end)
        |> Repo.unwrap_transaction()

      :error ->
        fun.(version)
    end
  rescue
    error in Postgrex.Error ->
      case error.postgres[:code] do
        code when code in [:lock_not_available, :serialization_failure] ->
          # A nested caller must roll back its transaction before doing any
          # further work on the connection after a PostgreSQL statement error.
          if Repo.in_transaction?(),
            do: Repo.rollback(:payment_policy_busy),
            else: {:error, :payment_policy_busy}

        _other ->
          reraise(error, __STACKTRACE__)
      end
  end

  defp run_locked(resource, version, fun) do
    # Same identity as Repo.document_version_xact_lock/2. Do not wait while a
    # manual retry may already hold PolicyRun or CanonicalVersion row locks.
    [[locked?]] =
      Repo.query!("SELECT pg_try_advisory_xact_lock(hashtextextended($1, 0))", [
        "#{version.tenant_id}:#{version.document_id}"
      ]).rows

    result =
      if locked? do
        document =
          Repo.one(
            from(document in resource,
              where:
                document.tenant_id == ^version.tenant_id and document.id == ^version.document_id,
              lock: "FOR UPDATE NOWAIT"
            )
          )

        run_head(document, version, fun)
      else
        {:error, :payment_policy_busy}
      end

    # Preserve the execution error if a nested action has already aborted
    # the connection; otherwise transaction completion reduces it to :rollback.
    case result do
      {:error, reason} -> Repo.rollback(reason)
      result -> result
    end
  end

  defp run_head(nil, _version, _fun), do: {:error, :payment_policy_target_missing}

  defp run_head(_document, version, fun) do
    current =
      Repo.one(
        from(head in CanonicalVersion,
          where:
            head.tenant_id == ^version.tenant_id and
              head.document_id == ^version.document_id and head.latest
        )
      )

    cond do
      is_nil(current) -> {:error, :payment_policy_head_missing}
      current.id != version.id -> {:ok, :skipped_superseded_payment}
      true -> fun.(current)
    end
  end
end
