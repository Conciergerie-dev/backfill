# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.CredoDiffTest do
  use ExUnit.Case, async: true

  @script Path.expand("../../../../../scripts/credo_diff.exs", __DIR__)

  test "a cached base still rejects new findings and a moved base is scanned again" do
    # Credo inherits configuration from all ancestor directories.
    dir =
      Path.join(
        System.tmp_dir!(),
        "credo-fixture-" <> Base.url_encode64(:crypto.strong_rand_bytes(8))
      )

    on_exit(fn -> File.rm_rf!(dir) end)

    File.mkdir_p!(Path.join(dir, "lib"))
    File.write!(Path.join(dir, "mix.lock"), "%{}")
    File.write!(Path.join(dir, ".credo.exs"), "%{configs: [%{name: \"default\"}]}")

    source = Path.join(dir, "lib/example.ex")
    File.write!(source, "defmodule Example do\n  @moduledoc false\nend\n")
    git!(dir, ~w(init -q))
    git!(dir, ~w(add .))
    git!(dir, ~w(commit -qm base))

    cache = Path.join(dir, "baseline")
    File.write!(cache, <<131, 104, 0>>)
    assert {cold, 0} = credo(dir, cache)
    assert cold =~ "Saved strict Credo baseline"

    assert {:ok, %{"dirname" => _, "fingerprint" => _, "issues" => []}} =
             cache |> File.read!() |> JSON.decode()

    File.write!(
      source,
      "defmodule Example do\n  @moduledoc false\n  def log, do: IO.inspect(1)\nend\n"
    )

    {warm, status} = credo(dir, cache)
    assert warm =~ "Reusing strict Credo baseline"
    assert warm =~ "IO.inspect"
    assert status != 0

    git!(dir, ~w(commit -qam advance))
    assert {changed, 0} = credo(dir, cache)
    assert changed =~ "Saved strict Credo baseline"
    assert changed =~ "added no issues"

    assert {:ok, %{"issues" => [%{"trigger" => "IO.inspect"}]}} =
             cache |> File.read!() |> JSON.decode()

    assert {reused_with_existing, 0} = credo(dir, cache)
    assert reused_with_existing =~ "Reusing strict Credo baseline"
    assert reused_with_existing =~ "added no issues"
  end

  test "round-trips issues with no_trigger sentinel and ignores invalid JSON cache" do
    dir =
      Path.join(
        System.tmp_dir!(),
        "credo-fixture-sentinel-" <> Base.url_encode64(:crypto.strong_rand_bytes(8))
      )

    on_exit(fn -> File.rm_rf!(dir) end)

    File.mkdir_p!(Path.join(dir, "test"))
    File.write!(Path.join(dir, "mix.lock"), "%{}")

    File.write!(
      Path.join(dir, ".credo.exs"),
      """
      %{
        configs: [
          %{
            name: "default",
            files: %{included: ["test/"]},
            checks: %{enabled: [{Credo.Check.Warning.WrongTestFileExtension, []}]}
          }
        ]
      }
      """
    )

    File.write!(Path.join(dir, "test/example_test.ex"), "defmodule ExampleTest do\nend\n")
    git!(dir, ~w(init -q))
    git!(dir, ~w(add .))
    git!(dir, ~w(commit -qm base))

    cache = Path.join(dir, "baseline")
    File.write!(cache, "{not valid json")
    assert {cold, 0} = credo(dir, cache)
    assert cold =~ "Saved strict Credo baseline"

    assert {:ok, %{"issues" => [%{"trigger" => %{"type" => "no_trigger"}}]}} =
             cache |> File.read!() |> JSON.decode()

    assert {warm, 0} = credo(dir, cache)
    assert warm =~ "Reusing strict Credo baseline"
    assert warm =~ "added no issues"

    unknown_check = "Elixir.UnknownCredoCheck#{System.unique_integer([:positive])}"
    {:ok, decoded} = cache |> File.read!() |> JSON.decode()
    [issue] = decoded["issues"]
    tampered = %{decoded | "issues" => [%{issue | "check" => unknown_check}]}
    File.write!(cache, JSON.encode!(tampered))

    assert {rebuilt, 0} = credo(dir, cache)
    assert rebuilt =~ "Saved strict Credo baseline"
    refute rebuilt =~ "Reusing strict Credo baseline"
  end

  defp credo(dir, cache) do
    pa_args =
      ["-pa", Path.expand("lib/*/ebin", Mix.Project.build_path())] ++ extra_credo_pz_args()

    System.cmd("elixir", pa_args ++ [@script, "HEAD"],
      cd: dir,
      env: [{"BACKFILL_CREDO_BASELINE", cache}, {"ELIXIR_ERL_OPTIONS", "+S 2:2"}],
      stderr_to_stdout: true
    )
  end

  # Credo is a root umbrella dep; in `make check` its beams live under `_build/dev`.
  defp extra_credo_pz_args do
    build_path = Mix.Project.build_path()

    if File.dir?(Path.join(build_path, "lib/credo/ebin")) do
      []
    else
      dev_build = build_path |> Path.dirname() |> Path.join("dev")
      credo_dep_pz_args(build_path, dev_build)
    end
  end

  defp credo_dep_pz_args(build_path, dev_build) do
    for app <- ["credo", "bunt", "file_system", "jason"],
        not File.dir?(Path.join(build_path, "lib/#{app}/ebin")),
        ebin = Path.join(dev_build, "lib/#{app}/ebin"),
        File.dir?(ebin),
        reduce: [] do
      acc -> acc ++ ["-pz", ebin]
    end
  end

  defp git!(dir, args) do
    {_, 0} =
      System.cmd(
        "git",
        [
          "-c",
          "user.name=Test",
          "-c",
          "user.email=test@example.com",
          "-c",
          "commit.gpgsign=false" | args
        ],
        cd: dir,
        stderr_to_stdout: true
      )
  end
end
