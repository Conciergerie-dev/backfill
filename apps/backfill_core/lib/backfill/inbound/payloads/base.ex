# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.Payloads.Base do
  @moduledoc """
  Base macro for inbound payload validators.

  This removes boilerplate by generating:
  - `validate/1` with a consistent cast/required/defaulting pipeline
  - a private `changeset/2`
  - standard error shaping (`{:error, {:invalid_payload, errors}}`)

  Modules only define their embedded_schema and pass config:

      defmodule Backfill.Inbound.Payloads.Payment do
        use Ecto.Schema
        use Backfill.Inbound.Payloads.Base,
          cast: [:payment_id, :amount, :currency, :status, ...],
          required: [:payment_id, :amount, :currency, :status],
          default_source_from: :payment_id

        embedded_schema do
          ...
        end
      end

  Optional hook:
  - If the module defines a public `after_base_changeset/1`,
    it will be invoked after the base pipeline.
  """

  import Ecto.Changeset

  defmacro __using__(opts) do
    cast_fields = Keyword.fetch!(opts, :cast)
    required_fields = Keyword.get(opts, :required, [])
    default_source_from = Keyword.get(opts, :default_source_from)

    quote do
      import Ecto.Changeset

      @base_cast_fields unquote(cast_fields)
      @base_required_fields unquote(required_fields)
      @default_source_from unquote(default_source_from)

      @doc """
      Validates incoming payload params and returns `{:ok, struct}` or
      `{:error, {:invalid_payload, errors}}`.
      """
      def validate(params) when is_map(params) do
        struct(__MODULE__)
        |> changeset(params)
        |> apply_validation()
      end

      def validate(_),
        do: {:error, {:invalid_payload, %{payload: ["must be a valid map"]}}}

      @doc """
      Returns the inbound payload cast/required contract for generated SDK artifacts.
      """
      def __payload_spec__ do
        %{
          cast: @base_cast_fields,
          required: @base_required_fields,
          default_source_from: @default_source_from
        }
      end

      defp changeset(schema, attrs) do
        schema
        |> cast(attrs, @base_cast_fields)
        |> validate_required(@base_required_fields)
        |> Backfill.Inbound.Payloads.Base.maybe_default_source_id(@default_source_from)
        |> Backfill.Inbound.Payloads.Base.maybe_after_base_changeset(__MODULE__)
      end

      defp apply_validation(%Ecto.Changeset{valid?: true} = changeset) do
        {:ok, apply_changes(changeset)}
      end

      defp apply_validation(%Ecto.Changeset{} = changeset) do
        {:error, {:invalid_payload, Backfill.Inbound.Payloads.Base.traverse_errors(changeset)}}
      end

      defoverridable validate: 1
    end
  end

  @doc false
  def maybe_default_source_id(changeset, nil), do: changeset

  def maybe_default_source_id(changeset, from_field) when is_atom(from_field) do
    source_id = get_field(changeset, :source_id)
    from_value = get_field(changeset, from_field)

    if is_nil(source_id) and is_binary(from_value) do
      put_change(changeset, :source_id, from_value)
    else
      changeset
    end
  end

  @doc false
  def maybe_after_base_changeset(changeset, module) do
    if function_exported?(module, :after_base_changeset, 1) do
      module.after_base_changeset(changeset)
    else
      changeset
    end
  end

  @doc false
  def traverse_errors(changeset) do
    Ecto.Changeset.traverse_errors(changeset, fn {msg, opts} ->
      Enum.reduce(opts, msg, fn {key, value}, acc ->
        String.replace(acc, "%{#{key}}", error_value_to_string(value))
      end)
    end)
  end

  defp error_value_to_string(value) when is_binary(value), do: value
  defp error_value_to_string(value) when is_atom(value), do: Atom.to_string(value)
  defp error_value_to_string(value) when is_number(value), do: to_string(value)
  defp error_value_to_string(value), do: inspect(value)
end
