# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Workers.CsvExportCleanupWorkerTest do
  use Backfill.DataCase, async: false

  alias Backfill.Domains.Platform
  alias Backfill.TenantsFixtures
  alias Backfill.Workers.CsvExportCleanupWorker

  for symlink_location <- [:base, :ancestor, :tenant, :nested, :file] do
    @symlink_location symlink_location

    test "does not follow #{@symlink_location} symlinks during cleanup" do
      location = @symlink_location
      tenant = TenantsFixtures.tenant_fixture()
      root = Path.join(System.tmp_dir!(), "csv_symlink_#{System.unique_integer([:positive])}")
      on_exit(fn -> File.rm_rf!(root) end)
      {base, protected_file, symlink} = symlink_fixture(location, root, tenant.id)

      File.write!(protected_file, "retain this file")
      File.touch!(protected_file, {{2000, 1, 1}, {0, 0, 0}})

      Platform.create_destination!(
        %{
          tenant_id: tenant.id,
          destination_type: "csv_export",
          enabled: true,
          config: %{"base_dir" => base, "retention_days" => 7}
        },
        tenant: tenant.id
      )

      assert :ok = CsvExportCleanupWorker.perform(%Oban.Job{args: %{}})
      assert File.read!(protected_file) == "retain this file"

      assert {:ok, %{type: :symlink}} = File.lstat(symlink)
    end
  end

  test "removes expired export files and idempotency markers for csv_export destinations" do
    tenant =
      TenantsFixtures.tenant_fixture(%{
        name: "CSV Cleanup Tenant",
        slug: "csv-cleanup-#{System.unique_integer([:positive])}"
      })

    base_dir =
      Path.join(System.tmp_dir!(), "csv_export_cleanup_#{System.unique_integer([:positive])}")

    on_exit(fn -> File.rm_rf!(base_dir) end)

    _dest =
      Platform.create_destination!(
        %{
          tenant_id: tenant.id,
          destination_type: "csv_export",
          enabled: true,
          config: %{"base_dir" => base_dir, "retention_days" => 7}
        },
        tenant: tenant.id
      )

    tenant_dir = Path.join(base_dir, tenant.id)
    idem_dir = Path.join([tenant_dir, ".idempotency"])

    File.mkdir_p!(idem_dir)

    expired_csv = Path.join(tenant_dir, "expired.csv")
    keep_csv = Path.join(tenant_dir, "keep.csv")
    expired_marker = Path.join(idem_dir, "expired.marker")
    keep_marker = Path.join(idem_dir, "keep.marker")

    File.write!(expired_csv, "a,b\n1,2\n")
    File.write!(keep_csv, "a,b\n3,4\n")
    File.write!(expired_marker, "done")
    File.write!(keep_marker, "done")

    old_dt = DateTime.add(DateTime.utc_now(), -(8 * 86_400), :second)

    old_time =
      {{old_dt.year, old_dt.month, old_dt.day}, {old_dt.hour, old_dt.minute, old_dt.second}}

    File.touch!(expired_csv, old_time)
    File.touch!(expired_marker, old_time)

    :ok = CsvExportCleanupWorker.perform(%Oban.Job{args: %{}})

    assert File.exists?(keep_csv)
    assert File.exists?(keep_marker)

    refute File.exists?(expired_csv)
    refute File.exists?(expired_marker)
  end

  for initial_scope <- [:cleared, :stale] do
    @initial_scope initial_scope

    @tag :tmp_dir
    test "cleans destinations in every tenant with #{@initial_scope} process scope", %{
      tmp_dir: base_dir
    } do
      tenants = for _ <- 1..2, do: TenantsFixtures.tenant_fixture()

      for tenant <- tenants do
        Platform.create_destination!(
          %{
            tenant_id: tenant.id,
            destination_type: "csv_export",
            enabled: true,
            config: %{"base_dir" => base_dir, "retention_days" => 7}
          },
          tenant: tenant.id,
          authorize?: false
        )

        tenant_dir = Path.join(base_dir, tenant.id)
        File.mkdir_p!(tenant_dir)
        expired = Path.join(tenant_dir, "expired.csv")
        File.write!(expired, "expired")
        File.touch!(expired, {{2000, 1, 1}, {0, 0, 0}})
        File.write!(Path.join(tenant_dir, "keep.csv"), "retained")
      end

      case @initial_scope do
        :cleared ->
          Process.delete(:current_tenant)
          Repo.clear_tenant()

        :stale ->
          stale_tenant_id = Ecto.UUID.generate()
          Process.put(:current_tenant, stale_tenant_id)
          Repo.put_tenant(stale_tenant_id)
      end

      assert :ok = CsvExportCleanupWorker.perform(%Oban.Job{args: %{}})

      for tenant <- tenants do
        refute File.exists?(Path.join([base_dir, tenant.id, "expired.csv"]))
        assert File.read!(Path.join([base_dir, tenant.id, "keep.csv"])) == "retained"
      end
    end
  end

  defp symlink_fixture(location, root, tenant_id) do
    outside = Path.join(root, "outside")
    base = Path.join(root, "exports")
    File.mkdir_p!(outside)

    case location do
      :base ->
        File.mkdir_p!(Path.join(outside, tenant_id))
        File.ln_s!(outside, base)
        {base, Path.join([outside, tenant_id, "expired.csv"]), base}

      :ancestor ->
        File.mkdir_p!(Path.join([outside, "exports", tenant_id]))
        File.ln_s!(outside, base)

        {Path.join(base, "exports"), Path.join([outside, "exports", tenant_id, "expired.csv"]),
         base}

      :tenant ->
        File.mkdir_p!(base)
        File.ln_s!(outside, Path.join(base, tenant_id))
        {base, Path.join(outside, "expired.csv"), Path.join(base, tenant_id)}

      :nested ->
        File.mkdir_p!(Path.join(base, tenant_id))
        File.ln_s!(outside, Path.join([base, tenant_id, "nested"]))
        {base, Path.join(outside, "expired.csv"), Path.join([base, tenant_id, "nested"])}

      :file ->
        File.mkdir_p!(Path.join(base, tenant_id))
        target = Path.join(outside, "expired.csv")
        File.ln_s!(target, Path.join([base, tenant_id, "expired.csv"]))
        {base, target, Path.join([base, tenant_id, "expired.csv"])}
    end
  end
end
