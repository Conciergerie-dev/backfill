# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Mix.Tasks.Schemas.Validate do
  @moduledoc """
  Validates generated finance JSON schema artifacts.

  This task:
  1. Validates that all schema files are valid JSON Schema draft-07
  2. Checks generated schema artifacts are in sync with contract authority
  3. Reports any validation errors

  Provider samples and CSV mapping examples are validated by dedicated tests.
  Generic `specs/finance/<schema>/example.json` files are not schema authority
  and are intentionally not required by this task.

  ## Usage

      mix schemas.validate
      mix schemas.validate --verbose
      mix schemas.validate --schema invoice
      mix schemas.validate --sync-generated

  ## Options

    * `--verbose` - Print detailed validation output
    * `--schema` - Validate only a specific schema type (e.g., invoice, payment)
    * `--sync-generated` - Rewrite generated schema artifacts before validating

  """
  use Boundary, check: [in: false, out: false]
  use Mix.Task

  alias Backfill.Contracts.SchemaArtifacts

  @shortdoc "Validates generated finance JSON schemas"

  @schemas_path "apps/backfill_core/priv/schemas/finance"

  @impl Mix.Task
  def run(args) do
    {opts, _, _} =
      OptionParser.parse(args,
        switches: [verbose: :boolean, schema: :string, sync_generated: :boolean]
      )

    verbose = Keyword.get(opts, :verbose, false)
    filter_schema = Keyword.get(opts, :schema)
    sync_generated = Keyword.get(opts, :sync_generated, false)

    sync_generated_artifacts(filter_schema, sync_generated, verbose)

    Mix.shell().info("Validating JSON schemas...")

    schemas = list_schemas(filter_schema)
    results = Enum.map(schemas, &validate_schema(&1, verbose))

    {valid, invalid} = Enum.split_with(results, fn {status, _, _} -> status == :ok end)

    Mix.shell().info("")
    Mix.shell().info("#{length(valid)} schemas validated successfully")

    if invalid != [] do
      Mix.shell().error("#{length(invalid)} schemas have errors:")

      for {:error, name, errors} <- invalid do
        Mix.shell().error("  - #{name}:")

        for error <- errors do
          Mix.shell().error("      #{error}")
        end
      end

      Mix.raise("Schema validation failed")
    else
      Mix.shell().info("All schemas are valid!")
    end
  end

  defp list_schemas(filter) do
    Path.wildcard(Path.join(@schemas_path, "*/v1.json"))
    |> Enum.map(fn path ->
      schema_name = path |> Path.dirname() |> Path.basename()
      {schema_name, path}
    end)
    |> maybe_filter_schemas(filter)
  end

  defp maybe_filter_schemas(schemas, nil), do: schemas

  defp maybe_filter_schemas(schemas, filter) do
    Enum.filter(schemas, fn {name, _} -> name == filter end)
  end

  defp validate_schema({name, schema_path}, verbose) do
    if verbose do
      Mix.shell().info("  Validating #{name}...")
    end

    # Read and parse schema
    schema_result =
      case File.read(schema_path) do
        {:ok, content} ->
          case Jason.decode(content) do
            {:ok, schema} -> {:ok, schema}
            {:error, reason} -> {:error, "Invalid JSON in schema: #{inspect(reason)}"}
          end

        {:error, reason} ->
          {:error, "Cannot read schema file: #{inspect(reason)}"}
      end

    errors =
      case schema_result do
        {:ok, schema} ->
          # Validate schema structure
          validate_schema_structure(name, schema)

        {:error, msg} ->
          [msg]
      end

    if errors == [] do
      {:ok, name, []}
    else
      {:error, name, errors}
    end
  end

  @doc """
  Validates a decoded schema map against draft-07 requirements and contract drift.
  """
  def validate_schema_structure(name, schema) do
    errors = []

    # Check required schema fields
    errors =
      if Map.has_key?(schema, "$schema") do
        errors
      else
        ["Missing $schema field" | errors]
      end

    errors =
      if Map.has_key?(schema, "type") do
        errors
      else
        ["Missing type field" | errors]
      end

    errors =
      if Map.has_key?(schema, "properties") or schema["type"] != "object" do
        errors
      else
        ["Object type missing properties field" | errors]
      end

    errors = validate_schema_resolution(schema, errors)

    errors =
      case generated_schema_name(name) do
        {:ok, generated_name} ->
          validate_generated_artifact(generated_name, schema, errors)

        :error ->
          errors
      end

    errors
  end

  defp generated_schema_name(name) when is_binary(name) do
    case Enum.find(SchemaArtifacts.artifact_names(), &(Atom.to_string(&1) == name)) do
      nil -> :error
      atom -> {:ok, atom}
    end
  end

  defp validate_schema_resolution(schema, errors) do
    case ExJsonSchema.Schema.resolve(schema) do
      {:ok, _resolved} -> errors
      {:error, reason} -> ["Schema resolution failed: #{inspect(reason)}" | errors]
      resolved when is_map(resolved) -> errors
    end
  rescue
    e -> ["Schema resolution failed: #{Exception.message(e)}" | errors]
  end

  defp validate_generated_artifact(generated_name, schema, errors) do
    generated_schema = SchemaArtifacts.schema!(generated_name)

    if schema == generated_schema do
      errors
    else
      ["Generated schema artifact is out of sync with contract output" | errors]
    end
  end

  defp sync_generated_artifacts(_filter_schema, false, _verbose), do: :ok

  defp sync_generated_artifacts(filter_schema, true, verbose) do
    SchemaArtifacts.artifact_names()
    |> maybe_filter_generated(filter_schema)
    |> Enum.each(fn name ->
      path = SchemaArtifacts.write!(name)

      if verbose do
        Mix.shell().info("  Synced generated schema artifact #{name} -> #{path}")
      end
    end)
  end

  defp maybe_filter_generated(names, nil), do: names

  defp maybe_filter_generated(names, filter) do
    Enum.filter(names, &(Atom.to_string(&1) == filter))
  end
end
