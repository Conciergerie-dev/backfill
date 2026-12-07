# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.GeneratedArtifacts do
  @moduledoc """
  Registry for checked-in generated artifacts derived from contract authority.

  Keeps JSON schemas under `priv/schemas/...` on one validation and sync path.
  """

  alias Backfill.Contracts.SchemaArtifacts

  @type generated_file :: %{
          category: :schema,
          label: String.t(),
          path: String.t(),
          contents: String.t()
        }

  @spec generated_files() :: [generated_file()]
  def generated_files do
    schema_files()
  end

  @spec drifted_files() :: [generated_file()]
  def drifted_files do
    Enum.filter(generated_files(), fn %{path: path, contents: contents} ->
      File.read(path) != {:ok, contents}
    end)
  end

  @spec sync!() :: [String.t()]
  def sync! do
    generated_files()
    |> Enum.map(fn %{path: path, contents: contents} ->
      File.mkdir_p!(Path.dirname(path))
      File.write!(path, contents)
      path
    end)
  end

  defp schema_files do
    Enum.map(SchemaArtifacts.artifact_names(), fn name ->
      %{
        category: :schema,
        label: Atom.to_string(name),
        path: SchemaArtifacts.schema_path!(name),
        contents: SchemaArtifacts.render!(name)
      }
    end)
  end
end
