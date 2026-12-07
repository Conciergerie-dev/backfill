# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Workers.CsvExportRetentionTest do
  use Backfill.DataCase, async: false

  alias Backfill.Domains.Platform
  alias Backfill.TenantsFixtures
  alias Backfill.Workers.CsvExportCleanupWorker

  test "an empty destination config does not interrupt retention or destination removal" do
    tenant = TenantsFixtures.tenant_fixture()

    destination =
      Platform.create_destination!(
        %{tenant_id: tenant.id, destination_type: "csv_export", config: nil},
        tenant: tenant.id,
        authorize?: false
      )

    assert :ok = CsvExportCleanupWorker.perform(%Oban.Job{args: %{}})
    change_destination(:destroy, destination, %{})
    assert cleanup_jobs(tenant.id) == []
  end

  @tag :tmp_dir
  test "disabled destinations still expire their stored files", %{tmp_dir: base} do
    {tenant, destination, path} = export_fixture(base)

    Platform.update_destination!(destination, %{enabled: false},
      tenant: tenant.id,
      authorize?: false
    )

    assert :ok = CsvExportCleanupWorker.perform(%Oban.Job{args: %{}})
    refute File.exists?(path)
  end

  for operation <- [:destroy, :relocate, :upsert] do
    @operation operation
    @tag :tmp_dir
    test "#{operation} preserves the previous location's expiration work", %{tmp_dir: base} do
      {tenant, destination, path} = export_fixture(base)
      old_config = destination.config
      config = %{old_config | "base_dir" => Path.join(base, "replacement")}

      change_destination(@operation, destination, config)
      [job] = cleanup_jobs(tenant.id)

      assert job.args["base_dir"] == old_config["base_dir"]
      assert job.args["retention_days"] == 7
      assert job.state == "available"
      assert DateTime.diff(job.scheduled_at, job.inserted_at, :second) <= 1

      fresh = Path.join(Path.dirname(path), "fresh.csv")
      File.write!(fresh, "retain until expiration")
      assert {:snooze, 86_400} = CsvExportCleanupWorker.perform(job)
      refute File.exists?(path)
      assert File.exists?(fresh)

      File.touch!(fresh, {{2000, 1, 1}, {0, 0, 0}})
      assert :ok = CsvExportCleanupWorker.perform(job)
      refute File.exists?(fresh)
    end
  end

  @tag :tmp_dir
  test "the current retention wins when a default root has a different spelling", %{tmp_dir: base} do
    {tenant, destination, path} = export_fixture(base)
    original = Application.fetch_env(:backfill_core, :csv_export_base_dir)
    Application.put_env(:backfill_core, :csv_export_base_dir, base)

    on_exit(fn ->
      case original do
        {:ok, value} -> Application.put_env(:backfill_core, :csv_export_base_dir, value)
        :error -> Application.delete_env(:backfill_core, :csv_export_base_dir)
      end
    end)

    Platform.update_destination!(
      destination,
      %{config: %{"base_dir" => base <> "/", "retention_days" => 30}},
      tenant: tenant.id,
      authorize?: false
    )

    touch_days_ago(path, 8)
    assert :ok = CsvExportCleanupWorker.perform(%Oban.Job{args: %{}})
    assert File.exists?(path)

    touch_days_ago(path, 31)
    assert :ok = CsvExportCleanupWorker.perform(%Oban.Job{args: %{}})
    refute File.exists?(path)
  end

  for enabled <- [true, false] do
    @enabled enabled
    @tag :tmp_dir
    test "retired work honors a reused location's current policy when enabled=#{enabled}", %{
      tmp_dir: base
    } do
      {tenant, destination, path} = export_fixture(base)

      moved =
        change_destination(:relocate, destination, %{
          "base_dir" => Path.join(base, "replacement"),
          "retention_days" => 7
        })

      [job] = cleanup_jobs(tenant.id)

      Platform.update_destination!(
        moved,
        %{enabled: @enabled, config: %{"base_dir" => base <> "/", "retention_days" => 30}},
        tenant: tenant.id,
        authorize?: false
      )

      touch_days_ago(path, 8)
      assert {:snooze, 86_400} = CsvExportCleanupWorker.perform(job)
      assert File.exists?(path)

      touch_days_ago(path, 31)
      assert :ok = CsvExportCleanupWorker.perform(job)
      refute File.exists?(path)
    end
  end

  for operation <- [:destroy, :relocate] do
    @operation operation
    @tag :tmp_dir
    test "#{operation} reloads the previous root when its input struct is stale", %{tmp_dir: base} do
      {tenant, stale_destination, _path} = export_fixture(base)
      second_root = Path.join(base, "second")

      change_destination(:relocate, stale_destination, %{
        "base_dir" => second_root,
        "retention_days" => 30
      })

      change_destination(@operation, stale_destination, %{
        "base_dir" => Path.join(base, "third"),
        "retention_days" => 60
      })

      assert cleanup_jobs(tenant.id)
             |> Enum.map(&{&1.args["base_dir"], &1.args["retention_days"]})
             |> Enum.sort() == Enum.sort([{base, 7}, {second_root, 30}])
    end
  end

  @tag :tmp_dir
  test "retired work retries an unreadable nested directory instead of losing its root", %{
    tmp_dir: base
  } do
    {tenant, destination, path} = export_fixture(base)
    change_destination(:destroy, destination, %{})
    [job] = cleanup_jobs(tenant.id)
    blocked = Path.join(Path.dirname(path), "inaccessible")
    File.mkdir!(blocked)
    File.write!(Path.join(blocked, "private.csv"), "synthetic export")
    File.chmod!(blocked, 0o000)
    on_exit(fn -> File.chmod(blocked, 0o700) end)

    # Hosts with DAC override privileges cannot reproduce EACCES; an invalid
    # directory still exercises the fail-closed cleanup result on those hosts.
    if File.ls(blocked) == {:error, :eacces} do
      assert {:snooze, 3_600} = CsvExportCleanupWorker.perform(job)
      assert File.exists?(path)
    else
      File.chmod!(blocked, 0o700)
      File.rm_rf!(Path.dirname(path))
      File.write!(Path.dirname(path), "not a directory")
      assert {:snooze, 3_600} = CsvExportCleanupWorker.perform(job)
      File.rm!(Path.dirname(path))
    end
  end

  @tag :tmp_dir
  test "retired work completes for an absent directory", %{tmp_dir: base} do
    {tenant, destination, path} = export_fixture(base)
    change_destination(:destroy, destination, %{})
    [job] = cleanup_jobs(tenant.id)
    File.rm_rf!(Path.dirname(path))

    assert :ok = CsvExportCleanupWorker.perform(job)
  end

  @tag :tmp_dir
  test "retired work retains its authority when the captured root disappears or is replaced", %{
    tmp_dir: base
  } do
    root = Path.join(base, "exports")
    {tenant, destination, path} = export_fixture(root)
    change_destination(:destroy, destination, %{})
    [job] = cleanup_jobs(tenant.id)
    assert job.args["root_identity"]["state"] == "present"
    moved = root <> "-offline"
    File.rename!(root, moved)

    assert {:snooze, 3_600} = CsvExportCleanupWorker.perform(job)
    File.mkdir!(root)
    assert {:snooze, 3_600} = CsvExportCleanupWorker.perform(job)
    File.rmdir!(root)
    File.rename!(moved, root)
    assert File.exists?(path)
    assert :ok = CsvExportCleanupWorker.perform(job)
    refute File.exists?(path)
  end

  @tag :tmp_dir
  test "a root never created at capture is explicitly empty", %{tmp_dir: base} do
    tenant = TenantsFixtures.tenant_fixture()
    root = Path.join(base, "never-used")

    assert {:ok, job} =
             CsvExportCleanupWorker.retain_location(tenant.id, %{"base_dir" => root},
               expect_files?: false
             )

    assert job.args["root_identity"] == %{"state" => "absent_empty"}
    assert :ok = CsvExportCleanupWorker.perform(job)
  end

  @tag :tmp_dir
  test "a missing retired root stays pending when exports may already exist", %{tmp_dir: base} do
    tenant = TenantsFixtures.tenant_fixture()
    root = Path.join(base, "unavailable")
    assert {:ok, job} = CsvExportCleanupWorker.retain_location(tenant.id, %{"base_dir" => root})
    assert job.args["root_identity"] == %{"state" => "unavailable"}
    assert {:snooze, 3_600} = CsvExportCleanupWorker.perform(job)
  end

  defp cleanup_jobs(tenant_id) do
    Repo.all(
      from(j in Oban.Job,
        where:
          j.worker == "Backfill.Workers.CsvExportCleanupWorker" and
            fragment("?->>'tenant_id'", j.args) == ^tenant_id
      )
    )
  end

  defp change_destination(operation, destination, config) do
    case operation do
      :destroy ->
        destination
        |> Ash.Changeset.for_destroy(:destroy, %{},
          tenant: destination.tenant_id,
          authorize?: false
        )
        |> Ash.destroy!()

      :relocate ->
        Platform.update_destination!(destination, %{config: config},
          tenant: destination.tenant_id,
          authorize?: false
        )

      :upsert ->
        Platform.create_destination!(
          %{tenant_id: destination.tenant_id, destination_type: "csv_export", config: config},
          tenant: destination.tenant_id,
          authorize?: false
        )
    end
  end

  defp touch_days_ago(path, days) do
    date = DateTime.add(DateTime.utc_now(), -days * 86_400, :second)
    File.touch!(path, {{date.year, date.month, date.day}, {date.hour, date.minute, date.second}})
  end

  defp export_fixture(base) do
    tenant = TenantsFixtures.tenant_fixture()

    destination =
      Platform.create_destination!(
        %{
          tenant_id: tenant.id,
          destination_type: "csv_export",
          enabled: true,
          config: %{"base_dir" => base, "retention_days" => 7}
        },
        tenant: tenant.id,
        authorize?: false
      )

    dir = Path.join(base, tenant.id)
    File.mkdir_p!(dir)
    path = Path.join(dir, "synthetic-export.csv")
    File.write!(path, "email\nprivacy@example.test\n")
    File.touch!(path, {{2000, 1, 1}, {0, 0, 0}})
    {tenant, destination, path}
  end
end
