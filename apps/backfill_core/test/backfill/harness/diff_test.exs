# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Harness.DiffTest do
  use ExUnit.Case, async: true

  alias Backfill.Harness.Diff

  @moduletag :tmp_dir

  describe "changed_files/2" do
    test "returns staged .ex files", %{tmp_dir: tmp_dir} do
      # Init a git repo in the tmp dir
      System.cmd("git", ["init"], cd: tmp_dir)
      System.cmd("git", ["config", "user.email", "test@test.com"], cd: tmp_dir)
      System.cmd("git", ["config", "user.name", "Test"], cd: tmp_dir)

      # Create an initial commit so HEAD exists
      File.write!(Path.join(tmp_dir, ".gitkeep"), "")
      System.cmd("git", ["add", "."], cd: tmp_dir)
      System.cmd("git", ["commit", "-m", "init"], cd: tmp_dir)

      # Write and stage a .ex file
      File.write!(Path.join(tmp_dir, "hello.ex"), "defmodule Hello, do: nil")
      System.cmd("git", ["add", "hello.ex"], cd: tmp_dir)

      assert {:ok, files} = Diff.changed_files(:staged, tmp_dir)
      assert "hello.ex" in files
    end

    test "filters out non-.ex files", %{tmp_dir: tmp_dir} do
      System.cmd("git", ["init"], cd: tmp_dir)
      System.cmd("git", ["config", "user.email", "test@test.com"], cd: tmp_dir)
      System.cmd("git", ["config", "user.name", "Test"], cd: tmp_dir)

      File.write!(Path.join(tmp_dir, ".gitkeep"), "")
      System.cmd("git", ["add", "."], cd: tmp_dir)
      System.cmd("git", ["commit", "-m", "init"], cd: tmp_dir)

      File.write!(Path.join(tmp_dir, "readme.txt"), "hello")
      System.cmd("git", ["add", "readme.txt"], cd: tmp_dir)

      assert {:ok, files} = Diff.changed_files(:staged, tmp_dir)
      assert files == []
    end
  end

  describe "repo_root/1" do
    test "returns repo root for a git directory", %{tmp_dir: tmp_dir} do
      System.cmd("git", ["init"], cd: tmp_dir)
      assert {:ok, root} = Diff.repo_root(tmp_dir)
      assert root == tmp_dir || Path.expand(root) == Path.expand(tmp_dir)
    end

    test "returns error for non-git directory" do
      # Use /tmp directly — it's outside any git repo
      non_git =
        Path.join(System.tmp_dir!(), "harness_test_no_git_#{System.unique_integer([:positive])}")

      File.mkdir_p!(non_git)

      on_exit(fn -> File.rm_rf!(non_git) end)

      assert {:error, _} = Diff.repo_root(non_git)
    end
  end
end
