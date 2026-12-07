# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.GenericInvoiceDependencyInventory do
  @moduledoc """
  Builds a read-only aggregate preflight for the retired generic Invoice connector.

  The report exposes no tenant, connection, import, quarantine, or Oban identifiers
  and no payloads, configuration, or secrets. Active/configured dependencies block
  removal; completed/cancelled imports, terminal Oban work, and resolved/failed
  quarantine records remain classified as readable historical evidence.
  """

  import Ecto.Query

  alias Backfill.Repo

  alias Backfill.Resources.{
    ImportJob,
    QuarantineRecord,
    TenantConnection
  }

  alias Backfill.TenantContext
  alias Backfill.Workers.ImportWorker

  @executable_oban_states ~w(available scheduled retryable executing)
  @historical_import_statuses ~w(completed cancelled)
  @historical_quarantine_statuses ~w(resolved failed)
  @schema_version 1

  @doc "Returns aggregate generic-connector dependency classifications for one tenant."
  @spec report(Ecto.UUID.t()) :: {:ok, map()} | {:error, term()}
  def report(tenant_id) when is_binary(tenant_id) do
    case Ecto.UUID.cast(tenant_id) do
      {:ok, _uuid} -> TenantContext.with(tenant_id, fn -> {:ok, build_report(tenant_id)} end)
      :error -> {:error, :invalid_tenant_id}
    end
  rescue
    error in [DBConnection.ConnectionError, Postgrex.Error] -> {:error, error}
  end

  def report(_tenant_id), do: {:error, :invalid_tenant_id}

  defp build_report(tenant_id) do
    connections =
      TenantConnection
      |> where(
        [connection],
        connection.tenant_id == ^tenant_id and connection.connector == "generic"
      )
      |> select([connection], connection.enabled)
      |> Repo.all()

    import_jobs =
      ImportJob
      |> where([job], job.tenant_id == ^tenant_id and job.connector == "generic")
      |> select([job], %{id: job.id, status: job.status})
      |> Repo.all()

    generic_import_ids = MapSet.new(import_jobs, & &1.id)

    oban_jobs =
      Oban.Job
      |> where(
        [job],
        job.worker == ^inspect(ImportWorker) and
          fragment("?->>'tenant_id' = ?", job.args, ^tenant_id)
      )
      |> select([job], %{args: job.args, state: job.state})
      |> Repo.all()
      |> Enum.filter(&MapSet.member?(generic_import_ids, &1.args["import_job_id"]))

    quarantines =
      QuarantineRecord
      |> where(
        [record],
        record.tenant_id == ^tenant_id and record.workflow == "generic.finance.invoice"
      )
      |> select([record], record.status)
      |> Repo.all()

    rows =
      Enum.map(connections, fn enabled ->
        %{
          "disposition" => "blocking_configured",
          "state" => if(enabled, do: "enabled", else: "disabled"),
          "surface" => "tenant_connection"
        }
      end) ++
        Enum.map(import_jobs, fn job ->
          state = to_string(job.status)

          %{
            "disposition" =>
              if(state in @historical_import_statuses,
                do: "historical_non_executable",
                else: "blocking_executable"
              ),
            "state" => state,
            "surface" => "import_job"
          }
        end) ++
        Enum.map(oban_jobs, fn job ->
          state = to_string(job.state)

          %{
            "disposition" =>
              if(state in @executable_oban_states,
                do: "blocking_executable",
                else: "historical_non_executable"
              ),
            "state" => state,
            "surface" => "oban_import_job"
          }
        end) ++
        Enum.map(quarantines, fn status ->
          state = to_string(status)

          %{
            "disposition" =>
              if(state in @historical_quarantine_statuses,
                do: "historical_readable",
                else: "blocking_replay_dependency"
              ),
            "state" => state,
            "surface" => "quarantine_record"
          }
        end)

    rows =
      rows
      |> Enum.frequencies()
      |> Enum.map(fn {row, count} -> Map.put(row, "count", count) end)
      |> Enum.sort_by(&{&1["disposition"], &1["surface"], &1["state"]})

    %{
      "blocking_total" => count_disposition(rows, "blocking_"),
      "historical_total" => count_disposition(rows, "historical_"),
      "rows" => rows,
      "schema_version" => @schema_version,
      "total" => Enum.sum(Enum.map(rows, & &1["count"]))
    }
  end

  defp count_disposition(rows, prefix) do
    Enum.reduce(rows, 0, fn row, count ->
      if String.starts_with?(row["disposition"], prefix),
        do: count + row["count"],
        else: count
    end)
  end
end
