# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Testing.JsonSchema do
  @moduledoc false

  alias ExJsonSchema.{Schema, Validator}

  @spec validate(map(), Path.t()) :: :ok | {:error, [map()]}
  def validate(value, schema_path) when is_map(value) do
    schema =
      schema_path
      |> File.read!()
      |> Jason.decode!()
      |> Schema.resolve()

    case Validator.validate(schema, value) do
      :ok ->
        :ok

      {:error, errors} ->
        {:error,
         Enum.map(errors, fn {message, path} ->
           %{path: path, message: message}
         end)}
    end
  end
end
