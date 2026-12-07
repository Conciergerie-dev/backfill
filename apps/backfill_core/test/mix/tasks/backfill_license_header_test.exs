# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Mix.Tasks.Backfill.LicenseHeaderTest do
  use ExUnit.Case, async: false

  alias Phoenix.HTML.Safe

  @task Mix.Tasks.Backfill.LicenseHeader

  setup do
    base_dir =
      Path.join([
        "tmp",
        "license_header_test",
        Integer.to_string(System.unique_integer([:positive]))
      ])

    File.mkdir_p!(base_dir)

    old_env = Application.get_env(:backfill_core, :license_header)

    Application.put_env(:backfill_core, :license_header,
      year: 2026,
      copyright_holder: "Backfill, Inc."
    )

    on_exit(fn ->
      File.rm_rf!(base_dir)

      if is_nil(old_env) do
        Application.delete_env(:backfill_core, :license_header)
      else
        Application.put_env(:backfill_core, :license_header, old_env)
      end
    end)

    %{base_dir: base_dir}
  end

  test "adds copyright header for elixir files", %{base_dir: base_dir} do
    file =
      write_file(base_dir, "apps/backfill_core/lib/example.ex", "defmodule Example do\nend\n")

    @task.run(["--path", Path.dirname(file)])

    content = File.read!(file)

    assert String.starts_with?(
             content,
             "# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only"
           )
  end

  test "adds copyright header for javascript files", %{base_dir: base_dir} do
    file = write_file(base_dir, "apps/backfill_app/lib/example.js", "console.log('hi')\n")

    @task.run(["--path", Path.dirname(file)])

    content = File.read!(file)

    assert String.starts_with?(
             content,
             "// Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only"
           )
  end

  test "preserves shebang for shell scripts", %{base_dir: base_dir} do
    file =
      write_file(base_dir, "apps/backfill_core/test/example.sh", "#!/usr/bin/env bash\necho hi\n")

    @task.run(["--path", file])

    content = File.read!(file)
    assert String.starts_with?(content, "#!/usr/bin/env bash\n\n# Copyright")
  end

  test "script headers preserve Python and Node shebangs", %{base_dir: dir} do
    for {filename, shebang, prefix} <- [
          {"generate.mjs", "#!/usr/bin/env node", "//"},
          {"package.py", "#!/usr/bin/env python3", "#"}
        ] do
      file = write_file(dir, filename, shebang <> "\n")
      @task.run(["--path", file])
      assert String.starts_with?(File.read!(file), shebang <> "\n\n" <> prefix <> " Copyright")
      @task.run(["--check", "--path", file])
    end
  end

  test "checking a vendored JavaScript file leaves its upstream license alone" do
    path = Path.expand("../../../../../apps/backfill_app/assets/vendor/topbar.js", __DIR__)
    assert File.regular?(path)
    @task.run(["--check", "--path", path])
  end

  test "HEEx license comments stay out of the rendered HTML", %{base_dir: dir} do
    file = write_file(dir, "example.html.heex", "<p>hello</p>")
    @task.run(["--path", file])

    assert File.read!(file) =~
             "<%!-- Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only --%>"

    @task.run(["--check", "--path", file])

    rendered =
      EEx.compile_file(file,
        engine: Phoenix.LiveView.TagEngine,
        caller: nil,
        source: File.read!(file),
        tag_handler: Phoenix.LiveView.HTMLEngine
      )
      |> Code.eval_quoted(assigns: %{})
      |> elem(0)
      |> Safe.to_iodata()
      |> IO.iodata_to_binary()

    assert String.trim(rendered) == "<p>hello</p>"
  end

  test "--check raises when headers are missing", %{base_dir: base_dir} do
    file =
      write_file(base_dir, "apps/backfill_core/lib/missing.ex", "defmodule Missing do\nend\n")

    original = File.read!(file)

    assert_raise Mix.Error, fn ->
      @task.run(["--check", "--path", file])
    end

    assert File.read!(file) == original
  end

  test "--check passes when headers exist", %{base_dir: base_dir} do
    body = "defmodule HasHeader do\nend\n"

    with_header = """
    # Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

    #{body}
    """

    file = write_file(base_dir, "apps/backfill_core/lib/has_header.ex", with_header)

    @task.run(["--check", "--path", file])

    assert File.read!(file) == with_header
  end

  test "a copyright mention inside application code is not a header", %{base_dir: dir} do
    file = write_file(dir, "example.exs", ~s(puts = "Copyright notice"))

    assert_raise Mix.Error, ~r/Missing copyright headers/, fn ->
      @task.run(["--check", "--path", file])
    end
  end

  test "a conflicting license is reported and preserved in both modes", %{base_dir: dir} do
    body = "# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: Apache-2.0\n"
    file = write_file(dir, "example.exs", body)

    for args <- [["--check"], []] do
      assert_raise Mix.Error, ~r/expected AGPL-3.0-only/, fn ->
        @task.run(args ++ ["--path", file])
      end

      assert File.read!(file) == body
    end
  end

  defp write_file(base_dir, relative_path, content) do
    path = Path.join(base_dir, relative_path)
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, content)
    path
  end
end
