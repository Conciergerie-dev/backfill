# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Csv.ResourceExporterTest do
  use ExUnit.Case, async: true

  alias Backfill.Csv.ResourceExporter

  @tenant_id Ecto.UUID.generate()

  describe "file_paths_for_export/4" do
    test "builds file path from table_name and export_id" do
      export_id = Ecto.UUID.generate()
      paths = ResourceExporter.file_paths_for_export(@tenant_id, export_id, "customers")

      assert Enum.any?(paths, fn path ->
               String.ends_with?(path, "customers_#{export_id}.csv") &&
                 String.contains?(path, @tenant_id)
             end)
    end

    test "includes default base dir" do
      paths = ResourceExporter.file_paths_for_export(@tenant_id, "some-id", "invoices")
      assert Enum.any?(paths, &String.starts_with?(&1, "/tmp/exports"))
    end

    test "includes custom base_dir when provided" do
      paths =
        ResourceExporter.file_paths_for_export(@tenant_id, "some-id", "invoices",
          base_dir: "/custom"
        )

      assert Enum.any?(paths, &String.starts_with?(&1, "/custom"))
    end

    test "uses custom file_name when provided" do
      paths =
        ResourceExporter.file_paths_for_export(@tenant_id, "id", "invoices",
          file_name: "custom.csv"
        )

      assert Enum.all?(paths, &String.ends_with?(&1, "custom.csv"))
    end

    test "deduplicates base dirs" do
      paths =
        ResourceExporter.file_paths_for_export(@tenant_id, "id", "invoices",
          base_dir: "/tmp/exports"
        )

      default_count = Enum.count(paths, &String.starts_with?(&1, "/tmp/exports"))
      assert default_count == 1
    end
  end
end
