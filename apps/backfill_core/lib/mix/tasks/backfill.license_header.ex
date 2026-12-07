# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Mix.Tasks.Backfill.LicenseHeader do
  @moduledoc """
  Adds or verifies copyright headers in source files.

  ## Usage

      # Check files (dry run)
      mix backfill.license_header --check

      # Add headers to files missing them
      mix backfill.license_header

      # Add/check headers under a specific path
      mix backfill.license_header --path apps/backfill_core

      # Verbose output
      mix backfill.license_header --verbose

  ## Configuration

  Configure in `config/config.exs`:

      config :backfill_core, :license_header,
        copyright_holder: "Backfill, Inc.",
        year: 2026

  """

  use Boundary, check: [in: false, out: false]
  use Mix.Task

  @shortdoc "Adds copyright headers to source files"

  @repo_root Path.expand("../../../../..", __DIR__)
  @connector_sdk Path.join(@repo_root, "packages/connector-sdk")
  @vendored_assets Path.join(@repo_root, "apps/backfill_app/assets/vendor")

  @default_paths [
    "apps/backfill_core/lib",
    "apps/backfill_core/test",
    "apps/backfill_app/assets/*.{js,mjs}",
    "apps/backfill_app/assets/js",
    "apps/backfill_app/lib",
    "apps/backfill_app/test",
    "ops/**/*.py",
    "tests/**/*.py",
    "scripts/**/*.{py,js,mjs}",
    "packages/*/scripts",
    "packages/connector-sdk/mix.exs",
    "packages/connector-sdk/lib",
    "packages/connector-sdk/test"
  ]

  @all_apps ["backfill_core", "backfill_app", "backfill_connector_sdk"]

  @file_types %{
    ~r/\.exs?$/ => :elixir,
    ~r/\.m?js$/ => :javascript,
    ~r/\.heex$/ => :heex,
    ~r/\.py$/ => :python,
    ~r/\.ts$/ => :javascript,
    ~r/\.sh$/ => :shell,
    ~r/\.sql$/ => :sql
  }

  @impl Mix.Task
  def run(args) do
    {opts, _, _} =
      OptionParser.parse(args,
        switches: [check: :boolean, verbose: :boolean, path: :string],
        aliases: [c: :check, v: :verbose, p: :path]
      )

    check_only? = Keyword.get(opts, :check, false)
    verbose? = Keyword.get(opts, :verbose, false)
    custom_path = Keyword.get(opts, :path)

    paths =
      if custom_path,
        do: [custom_path],
        else: Enum.flat_map(@default_paths, &Path.wildcard(Path.join(@repo_root, &1)))

    config = get_config()

    print_license_info()

    files = collect_files(paths)
    results = process_files(files, config, check_only?, verbose?)

    print_summary(results, check_only?)

    if check_only? and results.missing > 0 do
      Mix.raise("Missing copyright headers in #{results.missing} file(s)")
    end
  end

  defp print_license_info do
    Mix.shell().info("Copyright header configuration:")
    Mix.shell().info("  Apps: #{Enum.join(@all_apps, ", ")}")
    Mix.shell().info("")
  end

  defp get_config do
    app_config =
      Application.get_env(:backfill_core, :license_header, []) ||
        Application.get_env(:backfill, :license_header, [])

    %{
      copyright_holder: Keyword.get(app_config, :copyright_holder, "Backfill, Inc."),
      year: Keyword.get(app_config, :year, Date.utc_today().year)
    }
  end

  defp collect_files(paths) do
    paths
    |> Enum.filter(&File.exists?/1)
    |> Enum.flat_map(&expand_path/1)
    |> Enum.filter(&supported_file?/1)
    |> Enum.uniq()
    |> Enum.sort()
  end

  defp expand_path(path) do
    if File.dir?(path) do
      Path.wildcard(Path.join(path, "**/*"))
    else
      [path]
    end
  end

  defp supported_file?(path) do
    File.regular?(path) and not String.starts_with?(Path.expand(path), @vendored_assets <> "/") and
      Enum.any?(@file_types, fn {regex, _type} ->
        Regex.match?(regex, path)
      end)
  end

  defp get_file_type(path) do
    Enum.find_value(@file_types, :unknown, fn {regex, type} ->
      if Regex.match?(regex, path), do: type, else: nil
    end)
  end

  defp process_files(files, config, check_only?, verbose?) do
    results = %{ok: 0, added: 0, missing: 0}

    Enum.reduce(files, results, fn file, acc ->
      case process_file(file, config, check_only?, verbose?) do
        :ok ->
          %{acc | ok: acc.ok + 1}

        :added ->
          %{acc | added: acc.added + 1}

        :missing ->
          %{acc | missing: acc.missing + 1}
      end
    end)
  end

  defp process_file(path, config, check_only?, verbose?) do
    content = File.read!(path)
    file_type = get_file_type(path)

    license =
      if String.starts_with?(Path.expand(path), @connector_sdk <> "/"),
        do: "Apache-2.0",
        else: "AGPL-3.0-only"

    # Preserve historical years and refuse to overwrite existing license notices.
    notices =
      content
      |> String.split("\n", parts: 16)
      |> Enum.take(15)
      |> Enum.take_while(&Regex.match?(~r/^\s*(?:$|#|\/\/|--|\/\*|\*|<%!--|<!--)/, &1))
      |> Enum.filter(&Regex.match?(~r/\b(?:Copyright\b|SPDX-License-Identifier:)/, &1))

    expected = build_header(file_type, config, license)

    cond do
      Enum.map(notices, &String.replace(&1, ~r/Copyright \d{4}\b/, "Copyright #{config.year}")) ==
          [expected] ->
        if verbose?, do: Mix.shell().info("✓ #{path}")
        :ok

      notices != [] ->
        Mix.raise("Review existing copyright or license notice in #{path}; expected #{license}")

      check_only? ->
        Mix.shell().info("✗ #{path} - missing header")
        :missing

      true ->
        new_content = add_header(content, file_type, config, license)
        File.write!(path, new_content)
        Mix.shell().info("+ #{path}")
        :added
    end
  end

  defp add_header(content, file_type, config, license) do
    header = build_header(file_type, config, license)

    if String.starts_with?(content, "#!") and file_type in [:shell, :elixir, :python, :javascript] do
      [shebang | rest] = String.split(content, "\n", parts: 2)
      shebang <> "\n\n" <> header <> "\n\n" <> String.trim_leading(List.first(rest) || "", "\n")
    else
      header <> "\n\n" <> content
    end
  end

  defp build_header(file_type, config, license) do
    year = config.year
    holder = config.copyright_holder

    notice = "Copyright #{year} #{holder} SPDX-License-Identifier: #{license}"

    case file_type do
      :javascript -> "// " <> notice
      :sql -> "-- " <> notice
      :heex -> "<%!-- " <> notice <> " --%>"
      _ -> "# " <> notice
    end
  end

  defp print_summary(results, check_only?) do
    Mix.shell().info("")
    Mix.shell().info("Summary:")
    Mix.shell().info("  Already has header: #{results.ok}")

    if check_only? do
      print_check_only_summary(results)
    else
      print_update_summary(results)
    end
  end

  defp print_check_only_summary(results) do
    Mix.shell().info("  Missing header: #{results.missing}")

    if results.missing > 0 do
      Mix.shell().info("")
      Mix.shell().error("Run `mix backfill.license_header` to add missing headers.")
    end
  end

  defp print_update_summary(results) do
    Mix.shell().info("  Headers added: #{results.added}")
  end
end
