# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Uploads.BlobLifecycleTest do
  use ExUnit.Case, async: false
  import Bitwise, only: [band: 2]
  alias Backfill.Uploads

  @moduletag :tmp_dir
  setup {Req.Test, :verify_on_exit!}

  setup %{tmp_dir: root} do
    old =
      for key <- [:storage_backend, :storage_req_options, :local_storage_path],
          do: {key, Application.fetch_env(:backfill_core, key)}

    old_env =
      for key <- ~w(STORAGE_BUCKET SPACES_ENDPOINT SPACES_REGION SPACES_KEY SPACES_SECRET),
          do: {key, System.get_env(key)}

    Application.put_env(:backfill_core, :storage_backend, :s3)

    Application.put_env(:backfill_core, :storage_req_options,
      plug: {Req.Test, __MODULE__},
      retry: false
    )

    Application.put_env(:backfill_core, :local_storage_path, root)
    System.put_env("STORAGE_BUCKET", "synthetic-blob-test")
    System.put_env("SPACES_ENDPOINT", "https://sfo3.digitaloceanspaces.com")
    System.put_env("SPACES_REGION", "sfo3")
    System.put_env("SPACES_KEY", "synthetic-key")
    System.put_env("SPACES_SECRET", "synthetic-secret")

    on_exit(fn ->
      Enum.each(old, fn
        {key, {:ok, value}} -> Application.put_env(:backfill_core, key, value)
        {key, :error} -> Application.delete_env(:backfill_core, key)
      end)

      Enum.each(old_env, fn
        {key, nil} -> System.delete_env(key)
        {key, value} -> System.put_env(key, value)
      end)
    end)

    :ok
  end

  test "S3 bytes are private and removed on successful use" do
    Req.Test.expect(__MODULE__, fn conn ->
      Plug.Conn.send_resp(conn, 200, "synthetic private bytes")
    end)

    path =
      Uploads.with_blob("uploads/tenant/synthetic.pdf", fn path ->
        assert File.read!(path) == "synthetic private bytes"
        assert band(File.stat!(path).mode, 0o777) == 0o600
        assert band(File.stat!(Path.dirname(path)).mode, 0o777) == 0o700
        path
      end)

    refute File.exists?(path)
  end

  test "S3 callback failure still removes its plaintext copy" do
    Req.Test.expect(__MODULE__, fn conn -> Plug.Conn.send_resp(conn, 200, "synthetic") end)
    owner = self()

    assert_raise RuntimeError, "synthetic failure", fn ->
      Uploads.with_blob("uploads/tenant/synthetic.pdf", fn path ->
        send(owner, {:copy, path})
        raise "synthetic failure"
      end)
    end

    assert_received {:copy, path}
    refute File.exists?(path)
  end

  test "provider failure never enters the callback" do
    Req.Test.expect(__MODULE__, fn conn -> Plug.Conn.send_resp(conn, 503, "unavailable") end)

    assert_raise RuntimeError, ~r/Failed to fetch upload blob/, fn ->
      Uploads.with_blob("uploads/tenant/synthetic.pdf", fn _ -> flunk("no bytes available") end)
    end
  end

  test "local relative and absolute originals survive both success and exceptions", %{
    tmp_dir: root
  } do
    Application.put_env(:backfill_core, :storage_backend, :local)
    path = Path.join([root, "synthetic-blob-test", "uploads", "tenant", "original.pdf"])
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, "original")

    for key <- [path, "uploads/tenant/original.pdf"] do
      assert "original" = Uploads.with_blob(key, &File.read!/1)
      assert_raise RuntimeError, fn -> Uploads.with_blob(key, fn _ -> raise "expected" end) end
      assert File.read!(path) == "original"
    end
  end
end
