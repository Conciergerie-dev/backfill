# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Uploads.TempFilesTest do
  use ExUnit.Case, async: true
  import Bitwise, only: [band: 2]
  alias Backfill.Uploads.TempFiles

  @moduletag :tmp_dir

  setup %{tmp_dir: tmp_dir} do
    root = Path.join(tmp_dir, "managed")
    server = start_supervised!({TempFiles, root: root, name: nil})
    assert {:ok, 0} = TempFiles.cleanup(server)
    %{server: server, root: root}
  end

  test "private bytes are available only within the callback", %{server: server, root: root} do
    assert band(File.stat!(root).mode, 0o777) == 0o700

    path =
      TempFiles.with_file(
        "private synthetic bytes",
        fn path ->
          assert band(File.stat!(path).mode, 0o777) == 0o600
          assert File.read!(path) == "private synthetic bytes"
          path
        end,
        server
      )

    refute File.exists?(path)
  end

  test "return errors, raises, throws and exits all release their copy", %{
    server: server,
    root: root
  } do
    assert {:error, :expected} =
             TempFiles.with_file("private", fn _ -> {:error, :expected} end, server)

    assert_raise RuntimeError, "expected", fn ->
      TempFiles.with_file("private", fn _ -> raise "expected" end, server)
    end

    assert catch_throw(TempFiles.with_file("private", fn _ -> throw(:expected) end, server)) ==
             :expected

    assert catch_exit(TempFiles.with_file("private", fn _ -> exit(:expected) end, server)) ==
             :expected

    assert File.ls!(root) == []
  end

  test "a killed caller cannot abandon its copy", %{server: server} do
    parent = self()

    hold_file = fn path ->
      send(parent, {:materialized, path})
      Process.sleep(:infinity)
    end

    caller =
      start_supervised!({Task, fn -> TempFiles.with_file("private", hold_file, server) end})

    assert_receive {:materialized, path}, 5_000
    ref = Process.monitor(caller)
    assert File.exists?(path)
    assert {:error, :not_file_owner} = GenServer.call(server, {:release, path})
    assert File.exists?(path)
    Process.exit(caller, :kill)
    assert_receive {:DOWN, ^ref, :process, ^caller, :killed}, 5_000
    await_removal(path)
  end

  test "sweeps only expired unowned managed regular files", %{
    server: server,
    root: root,
    tmp_dir: tmp_dir
  } do
    stale = Path.join(root, String.duplicate("a", 32) <> ".blob")
    young = Path.join(root, String.duplicate("b", 32) <> ".blob")
    unrelated = Path.join(root, "keep.txt")
    outside = Path.join(tmp_dir, "original.pdf")
    symlink = Path.join(root, String.duplicate("c", 32) <> ".blob")
    hardlink = Path.join(root, String.duplicate("d", 32) <> ".blob")
    for path <- [stale, young, unrelated, outside], do: File.write!(path, "retain except stale")
    for path <- [stale, unrelated, outside], do: File.touch!(path, {{2000, 1, 1}, {0, 0, 0}})
    File.ln_s!(outside, symlink)
    File.ln!(outside, hardlink)

    TempFiles.with_file(
      "live",
      fn path ->
        File.touch!(path, {{2000, 1, 1}, {0, 0, 0}})
        assert {:ok, 1} = TempFiles.cleanup(server)
        assert File.read!(path) == "live"
      end,
      server
    )

    refute File.exists?(stale)
    for path <- [young, unrelated, outside, symlink, hardlink], do: assert(File.exists?(path))
  end

  test "a sweep limits deletion work and makes progress on the next pass", %{
    server: server,
    root: root
  } do
    for n <- 1..1001 do
      path =
        Path.join(
          root,
          String.pad_leading(String.downcase(Integer.to_string(n, 16)), 32, "0") <> ".blob"
        )

      File.write!(path, "synthetic")
      File.touch!(path, {{2000, 1, 1}, {0, 0, 0}})
    end

    assert {:ok, 1000} = TempFiles.cleanup(server)
    assert {:ok, 1} = TempFiles.cleanup(server)
  end

  test "startup reclaims an expired copy left by a previous owner process", %{tmp_dir: tmp_dir} do
    root = Path.join(tmp_dir, "restarted")
    File.mkdir!(root)
    File.chmod!(root, 0o700)
    path = Path.join(root, String.duplicate("e", 32) <> ".blob")
    File.write!(path, "abandoned")
    File.touch!(path, {{2000, 1, 1}, {0, 0, 0}})
    {:ok, server} = TempFiles.start_link(root: root, name: nil)
    assert {:ok, 0} = TempFiles.cleanup(server)
    refute File.exists?(path)
    GenServer.stop(server)
  end

  test "rejects a symlink or publicly accessible root", %{tmp_dir: tmp_dir} do
    public = Path.join(tmp_dir, "public")
    File.mkdir!(public)
    File.chmod!(public, 0o755)
    symlink = Path.join(tmp_dir, "symlink")
    File.ln_s!(public, symlink)

    for root <- [public, symlink] do
      assert {:error, {:unsafe_upload_temp_directory, :not_private_directory}} =
               GenServer.start(TempFiles, root: root)
    end
  end

  defp await_removal(path, attempts \\ 100)
  defp await_removal(path, 0), do: refute(File.exists?(path))

  defp await_removal(path, attempts) do
    if File.exists?(path) do
      receive do
      after
        10 -> await_removal(path, attempts - 1)
      end
    end
  end
end
