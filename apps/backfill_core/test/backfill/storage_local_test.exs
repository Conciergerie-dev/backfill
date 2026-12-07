# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.StorageLocalTest do
  use ExUnit.Case, async: false
  alias Backfill.Storage

  setup do
    root = Path.join(System.tmp_dir!(), "backfill-storage-#{System.unique_integer([:positive])}")
    original = Application.get_env(:backfill_core, :local_storage_path)
    backend = Application.get_env(:backfill_core, :storage_backend)
    Application.put_env(:backfill_core, :local_storage_path, root)
    Application.put_env(:backfill_core, :storage_backend, :local)

    on_exit(fn ->
      File.rm_rf!(root)

      if original,
        do: Application.put_env(:backfill_core, :local_storage_path, original),
        else: Application.delete_env(:backfill_core, :local_storage_path)

      if backend,
        do: Application.put_env(:backfill_core, :storage_backend, backend),
        else: Application.delete_env(:backfill_core, :storage_backend)
    end)

    %{root: root}
  end

  test "persists uploads, receipts, exports and PDFs under the configured root", %{root: root} do
    assert {:ok, upload} = Storage.put_upload("tenant", "upload", "bank.csv", "csv")
    assert {:ok, "csv"} = Storage.get_upload(upload)

    for {:ok, stored} <- [
          Storage.put_attachment("tenant", "document", "receipt.png", "receipt"),
          Storage.put_export("tenant", "report.csv", "report"),
          Storage.put_pdf("tenant", "invoice", "document", "pdf")
        ] do
      assert String.starts_with?(stored.path, root <> "/")
      assert {:ok, _bytes} = Storage.get_attachment(stored.key)
      assert :ok = Storage.delete_attachment(stored.key)
      assert {:error, :enoent} = Storage.get_attachment(stored.key)
    end

    assert {:error, :signed_download_required} = Storage.presigned_attachment_url(upload)
  end

  test "rejects traversal on reads, writes and deletes" do
    for key <- [
          "../secret",
          "/etc/passwd",
          "attachments/tenant/../../secret",
          "attachments//secret",
          "a\\b"
        ] do
      assert {:error, :invalid_storage_path} = Storage.get_attachment(key)
      assert {:error, :invalid_storage_path} = Storage.delete_attachment(key)
    end

    assert {:error, :invalid_storage_path} =
             Storage.put_attachment("../outside", "id", "file", "data")
  end

  test "rejects symlink files and directories", %{root: root} do
    assert {:ok, %{path: path, key: key}} =
             Storage.put_attachment("tenant", "document", "receipt", "ok")

    File.rm!(path)
    File.ln_s!("/etc/passwd", path)
    assert {:error, :invalid_storage_path} = Storage.get_attachment(key)
    assert {:error, :invalid_storage_path} = Storage.delete_attachment(key)
    File.rm_rf!(root)
    File.ln_s!(System.tmp_dir!(), root)
    assert {:error, :invalid_storage_path} = Storage.put_upload("tenant", "id", "file", "data")
  end
end
