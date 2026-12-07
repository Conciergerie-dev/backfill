# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.ExportPathTest do
  use ExUnit.Case, async: false

  alias BackfillWeb.ExportPath

  setup do
    previous_base_dir = Application.get_env(:backfill_core, :csv_export_base_dir)
    base_dir = Path.join(System.tmp_dir!(), "backfill_export_path_#{System.unique_integer()}")

    outside_dir =
      Path.join(System.tmp_dir!(), "backfill_export_outside_#{System.unique_integer()}")

    File.rm_rf!(base_dir)
    File.rm_rf!(outside_dir)
    File.mkdir_p!(base_dir)
    File.mkdir_p!(outside_dir)
    Application.put_env(:backfill_core, :csv_export_base_dir, base_dir)

    on_exit(fn ->
      if previous_base_dir do
        Application.put_env(:backfill_core, :csv_export_base_dir, previous_base_dir)
      else
        Application.delete_env(:backfill_core, :csv_export_base_dir)
      end

      File.rm_rf!(base_dir)
      File.rm_rf!(outside_dir)
    end)

    {:ok, base_dir: base_dir, outside_dir: outside_dir}
  end

  test "write_export_file!/3 writes under the configured export base directory", %{
    base_dir: base_dir
  } do
    tenant_id = Ecto.UUID.generate()

    path = ExportPath.write_export_file!(tenant_id, "export.csv", "a,b\n1,2\n")

    assert String.ends_with?(path, Path.join([Path.basename(base_dir), tenant_id, "export.csv"]))
    assert File.read!(path) == "a,b\n1,2\n"
  end

  test "write_export_file!/3 rejects path traversal filenames" do
    assert_raise ArgumentError, "invalid export file name", fn ->
      ExportPath.write_export_file!(Ecto.UUID.generate(), "../export.csv", "bad")
    end
  end

  test "validate_existing_file/1 accepts files under the configured export base directory", %{
    base_dir: base_dir
  } do
    tenant_id = Ecto.UUID.generate()
    path = Path.join([base_dir, tenant_id, "export.csv"])
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, "ok")

    assert {:ok, real_path} = ExportPath.validate_existing_file(path)

    assert String.ends_with?(
             real_path,
             Path.join([Path.basename(base_dir), tenant_id, "export.csv"])
           )
  end

  test "validate_existing_file/1 rejects files outside allowed export base directories", %{
    outside_dir: outside_dir
  } do
    path = Path.join(outside_dir, "export.csv")
    File.write!(path, "bad")

    assert {:error, :invalid_export_path} = ExportPath.validate_existing_file(path)
  end

  test "validate_existing_file/1 rejects symlinks that resolve outside the export base directory",
       %{
         base_dir: base_dir,
         outside_dir: outside_dir
       } do
    target_path = Path.join(outside_dir, "target.csv")
    link_path = Path.join(base_dir, "linked.csv")

    File.write!(target_path, "bad")
    File.ln_s!(target_path, link_path)

    assert {:error, :invalid_export_path} = ExportPath.validate_existing_file(link_path)
  end
end
