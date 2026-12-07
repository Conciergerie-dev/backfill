# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Testing.EvidenceWriter do
  @moduledoc "Writes validated JSON evidence and a concise Markdown review summary."

  alias Backfill.Testing.Evidence

  @spec write!(map(), Path.t()) :: %{manifest: Path.t(), summary: Path.t()}
  def write!(evidence, output_dir) when is_map(evidence) and is_binary(output_dir) do
    case Evidence.validate(evidence) do
      :ok -> :ok
      {:error, errors} -> raise ArgumentError, "invalid evidence: #{inspect(errors)}"
    end

    File.mkdir_p!(output_dir)
    manifest_path = Path.join(output_dir, "manifest.json")
    summary_path = Path.join(output_dir, "summary.md")

    File.write!(manifest_path, Jason.encode!(evidence, pretty: true) <> "\n")
    File.write!(summary_path, markdown(evidence))

    %{manifest: manifest_path, summary: summary_path}
  end

  @spec markdown(map()) :: String.t()
  def markdown(evidence) when is_map(evidence) do
    checks = evidence["checks"]
    passed = Enum.count(checks, &(&1["status"] == "passed"))
    failed = Enum.count(checks, &(&1["status"] in ["failed", "error"]))
    skipped = Enum.count(checks, &(&1["status"] == "skipped"))

    rows =
      Enum.map_join(checks, "\n", fn check ->
        "| `#{escape(check["id"])}` | #{check["status"]} | #{check["severity"]} | #{escape(check["message"])} |"
      end)

    """
    # Backfill verification evidence

    - Run: `#{evidence["run_id"]}`
    - Scenario: `#{evidence["scenario"]["id"]}`
    - Scenario hash: `#{evidence["scenario"]["hash"]}`
    - Status: **#{evidence["status"]}**
    - Checks: #{passed} passed, #{failed} failed, #{skipped} skipped

    | Check | Status | Severity | Result |
    |---|---|---|---|
    #{rows}
    """
  end

  @spec write_json!(term(), Path.t()) :: Path.t()
  def write_json!(value, path) when is_binary(path) do
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, Jason.encode!(value, pretty: true) <> "\n")
    path
  end

  defp escape(nil), do: ""

  defp escape(value) do
    value
    |> to_string()
    |> String.replace("|", "\\|")
    |> String.replace("\n", " ")
  end
end
