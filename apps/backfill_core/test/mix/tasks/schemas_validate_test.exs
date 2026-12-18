# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Mix.Tasks.Schemas.ValidateTest do
  use ExUnit.Case, async: true

  alias Backfill.Contracts.SchemaArtifacts
  alias Mix.Tasks.Schemas.Validate

  test "detects contract drift for generated schemas even before SchemaArtifacts is loaded" do
    beams = Path.expand("lib/*/ebin", Mix.Project.build_path())

    code = """
    drifted = %{
      "$schema" => "http://json-schema.org/draft-07/schema#",
      "type" => "object",
      "properties" => %{}
    }

    errors = Mix.Tasks.Schemas.Validate.validate_schema_structure("vendor_bill", drifted)
    IO.write(Enum.join(errors, "\\n"))
    """

    assert {output, 0} =
             System.cmd("elixir", ["-pa", beams, "-e", code],
               env: [{"ELIXIR_ERL_OPTIONS", "+S 2:2"}],
               stderr_to_stdout: true
             )

    assert output =~ "Generated schema artifact is out of sync with contract output"
  end

  test "accepts in-sync generated schemas and ignores non-generated names without creating atoms" do
    assert Validate.validate_schema_structure("invoice", SchemaArtifacts.schema!(:invoice)) == []

    unknown = "unregistered_schema_#{System.unique_integer([:positive])}"

    valid_schema = %{
      "$schema" => "http://json-schema.org/draft-07/schema#",
      "type" => "object",
      "properties" => %{}
    }

    assert Validate.validate_schema_structure(unknown, valid_schema) == []

    assert_raise ArgumentError, fn ->
      String.to_existing_atom(unknown)
    end
  end
end
