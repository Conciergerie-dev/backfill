# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.Projection do
  @moduledoc """
  Minimal projection grammar for deriving channel-specific views from a
  canonical contract.

  V1 supports:

  - `include`
  - `exclude`
  - `rename`
  - `casing`
  - one explicit `flatten` path for row projections

  Semantics that are easy to miss:

  - `{:object, ...}` and `{:array, {:object, ...}}` containers are traversed, not
    treated as leaf values. Including `:lines` therefore selects the container and
    recurses into its nested fields, while `{:array, :string}` remains a leaf value.
  - Row projections repeat non-flattened leaf values on every emitted row. That is
    intentional for denormalized export shapes such as invoice line CSV rows.
  - Struct values like `Decimal`, `Date`, and `DateTime` pass through normalization
    unchanged. This preserves typed scalar values, but it also means an unexpected
    nested struct will not be traversed as a map.
  """

  alias Backfill.Contracts.Field

  @type kind :: :object | :rows
  @type casing :: :snake_case | :camel_case | nil
  @type path_input :: atom() | String.t() | [atom() | String.t()]
  @type path :: [String.t()]

  @type t :: %__MODULE__{
          name: atom() | String.t() | nil,
          kind: kind(),
          source: module(),
          include: [path()],
          exclude: [path()],
          rename: %{String.t() => String.t()},
          casing: casing(),
          flatten: path() | nil
        }

  defstruct [
    :name,
    :kind,
    :source,
    include: [],
    exclude: [],
    rename: %{},
    casing: nil,
    flatten: nil
  ]

  @doc """
  Builds and validates a projection spec.
  """
  def new(opts) when is_list(opts) do
    spec =
      %__MODULE__{
        name: Keyword.get(opts, :name),
        kind: Keyword.get(opts, :kind, :object),
        source: Keyword.fetch!(opts, :source),
        include: normalize_paths(Keyword.get(opts, :include, [])),
        exclude: normalize_paths(Keyword.get(opts, :exclude, [])),
        rename: normalize_rename_map(Keyword.get(opts, :rename, %{})),
        casing: normalize_casing(Keyword.get(opts, :casing)),
        flatten: normalize_optional_path(Keyword.get(opts, :flatten))
      }

    case validate(spec) do
      :ok -> {:ok, spec}
      {:error, errors} -> {:error, errors}
    end
  end

  def new!(opts) do
    case new(opts) do
      {:ok, spec} -> spec
      {:error, errors} -> raise ArgumentError, Enum.join(errors, "; ")
    end
  end

  @doc """
  Validates a projection spec.
  """
  def validate(%__MODULE__{} = spec) do
    errors =
      []
      |> validate_source(spec)
      |> validate_kind(spec)
      |> validate_casing(spec)
      |> validate_paths(spec)
      |> validate_flatten(spec)
      |> validate_conflicts(spec)
      |> validate_row_output_keys(spec)

    if errors == [], do: :ok, else: {:error, Enum.reverse(errors)}
  end

  @doc """
  Projects a data map using the projection spec.
  """
  def project(%__MODULE__{} = spec, data) when is_map(data) do
    with :ok <- validate(spec) do
      normalized = normalize_input(data)

      case spec.kind do
        :object -> {:ok, project_object(spec, normalized)}
        :rows -> project_rows(spec, normalized)
      end
    end
  end

  def project(_spec, _data), do: {:error, ["projection input must be a map"]}

  def project!(%__MODULE__{} = spec, data) when is_map(data) do
    case project(spec, data) do
      {:ok, projected} -> projected
      {:error, errors} -> raise ArgumentError, Enum.join(errors, "; ")
    end
  end

  def project!(_spec, _data), do: raise(ArgumentError, "projection input must be a map")

  @doc """
  Projects selected leaf fields from an `:object` projection into a single flat map.
  """
  def project_flat(%__MODULE__{} = spec, data) when is_map(data) do
    with :ok <- validate(spec),
         :ok <- validate_flat_projection_kind(spec) do
      normalized = normalize_input(data)

      flat =
        spec
        |> selected_leaf_paths()
        |> Enum.reduce(%{}, fn path, acc ->
          Map.put(acc, flat_key(spec, path), get_in_path(normalized, path))
        end)

      {:ok, flat}
    end
  end

  def project_flat(_spec, _data), do: {:error, ["projection input must be a map"]}

  def project_flat!(%__MODULE__{} = spec, data) when is_map(data) do
    case project_flat(spec, data) do
      {:ok, projected} -> projected
      {:error, errors} -> raise ArgumentError, Enum.join(errors, "; ")
    end
  end

  def project_flat!(_spec, _data), do: raise(ArgumentError, "projection input must be a map")

  @doc """
  Builds JSON Schema for the projection output shape.
  """
  def json_schema(%__MODULE__{} = spec) do
    with :ok <- validate(spec) do
      schema =
        case spec.kind do
          :object -> build_object_json_schema(spec.source.fields(), [], spec)
          :rows -> build_rows_json_schema(spec)
        end

      {:ok, schema}
    end
  end

  def json_schema!(%__MODULE__{} = spec) do
    case json_schema(spec) do
      {:ok, schema} -> schema
      {:error, errors} -> raise ArgumentError, Enum.join(errors, "; ")
    end
  end

  @doc """
  Looks up the source field definition for a projection path.
  """
  def field(%__MODULE__{} = spec, path_input) do
    spec.source.fields()
    |> field_for_path(normalize_path(path_input))
  end

  @doc """
  Builds JSON Schema for a single projected field path.
  """
  def field_json_schema(%__MODULE__{} = spec, path_input) do
    case field(spec, path_input) do
      %Field{} = field -> {:ok, build_field_schema(field)}
      nil -> {:error, "unknown projection path"}
    end
  end

  def field_json_schema!(%__MODULE__{} = spec, path_input) do
    case field_json_schema(spec, path_input) do
      {:ok, schema} -> schema
      {:error, error} -> raise ArgumentError, error
    end
  end

  @doc """
  Returns the flattened output key for a projected path.
  """
  def flat_key(%__MODULE__{} = spec, path_input) do
    row_key(normalize_path(path_input), spec)
  end

  @doc """
  Returns enum filter options for a projected path.
  """
  def filter_options(%__MODULE__{} = spec, path_input) do
    case field(spec, path_input) do
      %Field{enum_values: values} when is_list(values) ->
        Enum.map(values, fn value -> {humanize(value), value} end)

      _ ->
        []
    end
  end

  @doc """
  Returns the selected leaf paths for the projection.
  """
  def selected_leaf_paths(%__MODULE__{} = spec) do
    spec
    |> source_leaf_paths()
    |> Enum.filter(&leaf_selected?(&1, spec))
  end

  defp project_object(spec, normalized) do
    spec.source.fields()
    |> project_object_fields(normalized, [], spec)
  end

  defp project_object_fields(fields, input, prefix, spec) do
    Enum.reduce(fields, %{}, fn %Field{} = field, acc ->
      path = prefix ++ [Atom.to_string(field.name)]

      if traverse_path?(path, spec) do
        key = object_key(path, spec)
        value = Map.get(input, List.last(path))

        case field.type do
          {:object, nested_fields} ->
            nested_value =
              if is_map(value) do
                project_object_fields(nested_fields, normalize_input(value), path, spec)
              else
                nil
              end

            if is_nil(nested_value) and not exact_path_included?(path, spec) do
              acc
            else
              Map.put(acc, key, nested_value || %{})
            end

          {:array, {:object, nested_fields}} ->
            nested_value =
              cond do
                is_list(value) ->
                  Enum.map(value, fn item ->
                    project_object_fields(nested_fields, normalize_input(item), path, spec)
                  end)

                is_nil(value) ->
                  nil

                true ->
                  []
              end

            if is_nil(nested_value) and not exact_path_included?(path, spec) do
              acc
            else
              Map.put(acc, key, nested_value || [])
            end

          _ ->
            if leaf_selected?(path, spec) do
              Map.put(acc, key, value)
            else
              acc
            end
        end
      else
        acc
      end
    end)
  end

  defp project_rows(%__MODULE__{flatten: flatten_path} = spec, normalized) do
    case get_in_path(normalized, flatten_path) do
      rows when is_list(rows) ->
        leaf_paths = selected_leaf_paths(spec)

        {child_paths, parent_paths} =
          Enum.split_with(leaf_paths, &descendant_path?(flatten_path, &1))

        projected_rows =
          Enum.map(rows, fn row ->
            normalized_row = normalize_input(row)

            acc =
              Enum.reduce(parent_paths, %{}, fn path, out ->
                Map.put(out, row_key(path, spec), get_in_path(normalized, path))
              end)

            Enum.reduce(child_paths, acc, fn path, out ->
              relative_path = Enum.drop(path, length(flatten_path))
              Map.put(out, row_key(path, spec), get_in_path(normalized_row, relative_path))
            end)
          end)

        {:ok, projected_rows}

      _ ->
        {:error, ["flatten path #{path_to_string(flatten_path)} did not resolve to a list"]}
    end
  end

  defp validate_source(errors, %__MODULE__{source: source}) do
    if is_atom(source) and Code.ensure_loaded?(source) and function_exported?(source, :fields, 0) do
      errors
    else
      ["source must be a contract module with fields/0" | errors]
    end
  end

  defp validate_kind(errors, %__MODULE__{kind: kind}) when kind in [:object, :rows], do: errors
  defp validate_kind(errors, _spec), do: ["kind must be :object or :rows" | errors]

  defp validate_casing(errors, %__MODULE__{casing: casing})
       when casing in [nil, :snake_case, :camel_case],
       do: errors

  defp validate_casing(errors, _spec), do: ["casing must be :snake_case or :camel_case" | errors]

  defp validate_paths(errors, %__MODULE__{} = spec) do
    path_errors =
      spec.include
      |> Enum.map(&validate_known_path(spec, &1, "include"))
      |> Kernel.++(Enum.map(spec.exclude, &validate_known_path(spec, &1, "exclude")))
      |> Kernel.++(
        Enum.map(Map.keys(spec.rename), &validate_known_path(spec, normalize_path(&1), "rename"))
      )
      |> Enum.reject(&is_nil/1)

    Enum.reverse(path_errors) ++ errors
  end

  defp validate_flatten(errors, %__MODULE__{kind: :object, flatten: flatten})
       when not is_nil(flatten) do
    ["flatten is only supported for :rows projections" | errors]
  end

  defp validate_flatten(errors, %__MODULE__{kind: :rows, flatten: nil}) do
    ["rows projections require a flatten path" | errors]
  end

  defp validate_flatten(errors, %__MODULE__{flatten: nil}), do: errors

  defp validate_flatten(errors, %__MODULE__{} = spec) do
    case field_for_path(spec.source.fields(), spec.flatten) do
      %Field{type: {:array, {:object, _nested_fields}}} ->
        errors

      %Field{} ->
        ["flatten path must point to an array of objects" | errors]

      nil ->
        [
          "flatten path #{path_to_string(spec.flatten)} is not defined on source contract"
          | errors
        ]
    end
  end

  defp validate_conflicts(errors, %__MODULE__{} = spec) do
    shared =
      spec.include
      |> Enum.filter(&(&1 in spec.exclude))
      |> Enum.map(&"path #{path_to_string(&1)} cannot appear in both include and exclude")

    Enum.reverse(shared) ++ errors
  end

  defp validate_row_output_keys(errors, %__MODULE__{kind: :rows} = spec) do
    duplicates =
      spec
      |> selected_leaf_paths()
      |> Enum.group_by(&row_key(&1, spec))
      |> Enum.filter(fn {_key, paths} -> length(paths) > 1 end)
      |> Enum.map(fn {key, _paths} -> "row projection output key collision: #{key}" end)

    Enum.reverse(duplicates) ++ errors
  end

  defp validate_row_output_keys(errors, _spec), do: errors

  defp validate_flat_projection_kind(%__MODULE__{kind: :object}), do: :ok

  defp validate_flat_projection_kind(_spec),
    do: {:error, ["project_flat only supports :object projections"]}

  defp validate_known_path(spec, path, label) do
    if path_exists?(spec.source.fields(), path) do
      nil
    else
      "#{label} path #{path_to_string(path)} is not defined on source contract"
    end
  end

  defp traverse_path?(path, %__MODULE__{} = spec) do
    not excluded_by_ancestor?(path, spec.exclude) and
      (spec.include == [] or Enum.any?(spec.include, &(prefix?(&1, path) or prefix?(path, &1))))
  end

  defp leaf_selected?(path, %__MODULE__{} = spec) do
    not excluded_by_ancestor?(path, spec.exclude) and
      (spec.include == [] or Enum.any?(spec.include, &prefix?(&1, path)))
  end

  defp exact_path_included?(path, %__MODULE__{} = spec) do
    path in spec.include
  end

  defp excluded_by_ancestor?(path, exclude_paths) do
    Enum.any?(exclude_paths, &prefix?(&1, path))
  end

  defp source_leaf_paths(%__MODULE__{source: source}) do
    leaf_paths(source.fields())
  end

  defp leaf_paths(fields, prefix \\ []) do
    Enum.flat_map(fields, fn %Field{} = field ->
      path = prefix ++ [Atom.to_string(field.name)]

      case field.type do
        # Object containers are traversed so include/exclude rules can select nested
        # leaves. Arrays of primitives remain leaf values and are emitted as-is.
        {:object, nested_fields} ->
          leaf_paths(nested_fields, path)

        {:array, {:object, nested_fields}} ->
          leaf_paths(nested_fields, path)

        _ ->
          [path]
      end
    end)
  end

  defp field_for_path(fields, [segment]) do
    Enum.find(fields, &match_field?(&1, segment))
  end

  defp field_for_path(fields, [segment | rest]) do
    case Enum.find(fields, &match_field?(&1, segment)) do
      %Field{type: {:object, nested_fields}} ->
        field_for_path(nested_fields, rest)

      %Field{type: {:array, {:object, nested_fields}}} ->
        field_for_path(nested_fields, rest)

      _ ->
        nil
    end
  end

  defp field_for_path(_fields, _path), do: nil

  defp path_exists?(fields, path), do: match?(%Field{}, field_for_path(fields, path))

  defp match_field?(%Field{name: name}, segment), do: Atom.to_string(name) == segment

  defp descendant_path?(parent, child) do
    length(child) > length(parent) and prefix?(parent, child)
  end

  defp prefix?(prefix_path, path) do
    Enum.take(path, length(prefix_path)) == prefix_path
  end

  defp get_in_path(data, []), do: data

  defp get_in_path(data, [segment | rest]) when is_map(data) do
    data
    |> Map.get(segment)
    |> get_in_path(rest)
  end

  defp get_in_path(_data, _path), do: nil

  defp row_key(path, %__MODULE__{} = spec) do
    path
    |> path_to_string("_")
    |> maybe_rename(path, spec)
    |> apply_casing(spec.casing)
  end

  defp object_key(path, %__MODULE__{} = spec) do
    path
    |> List.last()
    |> maybe_rename(path, spec)
    |> apply_casing(spec.casing)
  end

  defp maybe_rename(default, path, %__MODULE__{rename: rename}) do
    Map.get(rename, path_to_string(path), default)
  end

  defp apply_casing(key, nil), do: key
  defp apply_casing(key, :snake_case), do: Macro.underscore(key)
  defp apply_casing(key, :camel_case), do: Macro.camelize(key) |> lower_first()

  defp lower_first(<<first::utf8, rest::binary>>) do
    String.downcase(<<first::utf8>>) <> rest
  end

  defp lower_first(""), do: ""

  defp normalize_paths(paths) when is_list(paths), do: Enum.map(paths, &normalize_path/1)
  defp normalize_paths(_), do: []

  defp normalize_optional_path(nil), do: nil
  defp normalize_optional_path(path), do: normalize_path(path)

  defp normalize_path(path) when is_atom(path), do: [Atom.to_string(path)]

  defp normalize_path(path) when is_binary(path) do
    path
    |> String.split(".", trim: true)
    |> Enum.map(&normalize_segment/1)
  end

  defp normalize_path(path) when is_list(path), do: Enum.map(path, &normalize_segment/1)

  defp normalize_segment(segment) when is_atom(segment), do: Atom.to_string(segment)
  defp normalize_segment(segment) when is_binary(segment), do: segment

  defp normalize_rename_map(rename) when is_list(rename),
    do: rename |> Enum.into(%{}) |> normalize_rename_map()

  defp normalize_rename_map(rename) when is_map(rename) do
    Map.new(rename, fn {source, target} ->
      {path_to_string(normalize_path(source)), normalize_output_key(target)}
    end)
  end

  defp normalize_rename_map(_), do: %{}

  defp normalize_output_key(key) when is_atom(key), do: Atom.to_string(key)
  defp normalize_output_key(key) when is_binary(key), do: key

  defp normalize_casing(nil), do: nil
  defp normalize_casing(:snakeCase), do: :snake_case
  defp normalize_casing(:snake_case), do: :snake_case
  defp normalize_casing(:camelCase), do: :camel_case
  defp normalize_casing(:camel_case), do: :camel_case
  defp normalize_casing(casing), do: casing

  defp normalize_input(%_{} = value), do: value

  defp normalize_input(map) when is_map(map) do
    Map.new(map, fn
      {key, value} when is_atom(key) -> {Atom.to_string(key), normalize_input(value)}
      {key, value} -> {key, normalize_input(value)}
    end)
  end

  defp normalize_input(list) when is_list(list), do: Enum.map(list, &normalize_input/1)
  defp normalize_input(value), do: value

  defp path_to_string(path), do: path_to_string(path, ".")
  defp path_to_string(path, separator) when is_list(path), do: Enum.join(path, separator)

  defp humanize(str) when is_binary(str) do
    str
    |> String.replace("_", " ")
    |> String.split(" ")
    |> Enum.map_join(" ", &String.capitalize/1)
  end

  defp build_object_json_schema(fields, prefix, spec) do
    {properties, required} =
      Enum.reduce(fields, {%{}, []}, fn %Field{} = field, {properties, required} ->
        path = prefix ++ [Atom.to_string(field.name)]

        if traverse_path?(path, spec) do
          case build_property_schema(field, path, spec) do
            nil ->
              {properties, required}

            property_schema ->
              key = object_key(path, spec)
              required = if field.required, do: required ++ [key], else: required
              {Map.put(properties, key, property_schema), required}
          end
        else
          {properties, required}
        end
      end)

    %{"type" => "object", "properties" => properties}
    |> maybe_put_required(required)
  end

  defp build_property_schema(%Field{type: {:object, nested_fields}} = field, path, spec) do
    nested_schema = build_object_json_schema(nested_fields, path, spec)

    if map_size(nested_schema["properties"]) > 0 or exact_path_included?(path, spec) do
      field
      |> base_type_schema(nested_schema)
      |> maybe_put_description(field)
      |> maybe_put_enum(field)
    end
  end

  defp build_property_schema(%Field{type: {:array, {:object, nested_fields}}} = field, path, spec) do
    item_schema = build_object_json_schema(nested_fields, path, spec)

    if map_size(item_schema["properties"]) > 0 or exact_path_included?(path, spec) do
      %{"type" => "array", "items" => item_schema}
      |> maybe_put_description(field)
      |> maybe_put_enum(field)
    end
  end

  defp build_property_schema(%Field{} = field, path, spec) do
    if leaf_selected?(path, spec) do
      field
      |> build_field_schema()
    end
  end

  defp build_rows_json_schema(spec) do
    {properties, required} =
      Enum.reduce(selected_leaf_paths(spec), {%{}, []}, fn path, {properties, required} ->
        field = field_for_path(spec.source.fields(), path)
        key = row_key(path, spec)
        required = if field.required, do: required ++ [key], else: required
        {Map.put(properties, key, build_field_schema(field)), required}
      end)

    %{"type" => "object", "properties" => properties}
    |> maybe_put_required(required)
  end

  defp build_field_schema(%Field{} = field) do
    field.type
    |> build_type_schema()
    |> maybe_put_description(field)
    |> maybe_put_enum(field)
  end

  defp build_type_schema({:object, _fields} = type),
    do: base_type_schema(type, %{"type" => "object"})

  defp build_type_schema({:array, inner}) do
    %{"type" => "array", "items" => build_type_schema(inner)}
  end

  defp build_type_schema(type) do
    %{"type" => json_type(type)}
    |> maybe_put_format(type)
  end

  defp base_type_schema(_type, schema), do: schema

  defp maybe_put_description(schema, field) do
    description = Map.get(field, :label) || Map.get(field, :doc)
    if description, do: Map.put(schema, "description", description), else: schema
  end

  defp maybe_put_enum(schema, %Field{enum_values: values}) when is_list(values) do
    Map.put(schema, "enum", values)
  end

  defp maybe_put_enum(schema, _field), do: schema

  defp maybe_put_format(schema, :date), do: Map.put(schema, "format", "date")
  defp maybe_put_format(schema, :datetime), do: Map.put(schema, "format", "date-time")
  defp maybe_put_format(schema, :uuid), do: Map.put(schema, "format", "uuid")
  defp maybe_put_format(schema, _type), do: schema

  defp maybe_put_required(schema, []), do: schema
  defp maybe_put_required(schema, required), do: Map.put(schema, "required", required)

  defp json_type(:string), do: "string"
  defp json_type(:uuid), do: "string"
  defp json_type(:decimal), do: "string"
  defp json_type(:integer), do: "integer"
  defp json_type(:boolean), do: "boolean"
  defp json_type(:date), do: "string"
  defp json_type(:datetime), do: "string"
  defp json_type(:map), do: "object"
end
