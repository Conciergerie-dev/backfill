# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.Schema do
  @moduledoc """
  DSL macro for defining portable data contracts.

  Each canonical object gets a contract module that defines its portable field
  schema. All channels — CSV export/import, REST API tools, and the web UI —
  derive their field definitions from this contract.

  ## Example

      defmodule Backfill.Contracts.Surface.Customer do
        use Backfill.Contracts.Schema

        contract do
          field :customer_id, :string, required: true, identity: true, label: "Customer ID"
          field :name, :string, required: true, label: "Name", sortable: true
          field :email, :string, label: "Email", sortable: true
          field :currency, :string, default: "USD", label: "Currency"
          field :source_system, :string, system: true, label: "Source"
          field :metadata, :map, default: %{}
        end
      end
  """

  alias Backfill.Contracts.Field
  alias Backfill.Contracts.Types
  alias Backfill.Money.Currency, as: MoneyCurrency

  @common_field_docs %{
    id:
      "Backfill canonical record ID assigned after persistence. This is distinct from the source-system ID.",
    source_id:
      "Stable external record ID from the source system. Backfill uses this with source_system and, when present, connection_id for idempotent imports and upserts.",
    source_system:
      "Connector or provider that supplied the record, such as stripe, shopify, qbo, csv_upload, or manual.",
    connection_id:
      "Backfill tenant connection ID that scopes records to a specific external account, store, realm, or integration instance. It may participate in source identity without being required on every create payload.",
    subsidiary_id:
      "Business entity or subsidiary identifier for multi-entity accounting. Leave blank when the tenant does not use subsidiaries.",
    document_date:
      "Date on the source document, such as the invoice date. Used for document-period reporting; when omitted, invoice normalization derives it from issued_at when possible.",
    effective_date:
      "Accounting effective date for reporting, posting, and period cutoffs. Defaults to document_date when omitted.",
    issued_at:
      "Timestamp when the source system issued, created, or finalized the document. Backfill can use its date to derive document_date and effective_date.",
    line_number:
      "One-based display order of the line within the document. Use for ordering and presentation, not stable identity.",
    line_key:
      "Backfill-stable key for the line within this document. Use it for line-scoped extension fields or matching when no provider line_ref is available.",
    line_ref:
      "Provider-native line reference. Use it to match the same source line across document versions and related documents.",
    line_type:
      "Normalized kind of line, such as product, service, discount, tax, shipping, subtotal, or description_only. Used for rollups and posting behavior.",
    detail:
      "Typed line-detail payload. It normalizes selected flat line fields into item, discount, subtotal, or description_only shapes so consumers can branch on line kind without inferring from loose fields; the flat line fields remain the canonical compatibility surface."
  }

  defmacro __using__(_opts) do
    quote do
      import Backfill.Contracts.Schema,
        only: [
          contract: 1,
          field: 2,
          field: 3,
          object: 1,
          array_of: 1,
          prop: 2,
          prop: 3
        ]

      Module.register_attribute(__MODULE__, :contract_fields, accumulate: true)
      @before_compile Backfill.Contracts.Schema
    end
  end

  defmacro contract(do: block) do
    block
  end

  defmacro field(name, type, opts \\ []) do
    resolved_type = resolve_contract_type(type, __CALLER__)
    doc = Keyword.get(opts, :doc) || inferred_field_doc(name, Keyword.get(opts, :source))

    quote do
      @contract_fields %Backfill.Contracts.Field{
        name: unquote(name),
        type: unquote(resolved_type),
        required: unquote(Keyword.get(opts, :required, false)),
        identity: unquote(Keyword.get(opts, :identity, false)),
        default: unquote(Keyword.get(opts, :default, nil)),
        source: unquote(Keyword.get(opts, :source, nil)),
        system: unquote(Keyword.get(opts, :system, false)),
        composite: unquote(Keyword.get(opts, :composite, false)),
        computed: unquote(Keyword.get(opts, :computed, false)),
        enum_values: unquote(Keyword.get(opts, :enum, nil)),
        label: unquote(Keyword.get(opts, :label, nil)),
        sortable: unquote(Keyword.get(opts, :sortable, false)),
        doc: unquote(doc)
      }
    end
  end

  defmacro array_of(type) do
    resolved_type = resolve_contract_type(type, __CALLER__)

    quote do
      {:array, unquote(resolved_type)}
    end
  end

  defmacro object(do: block) do
    fields =
      block
      |> block_to_expressions()
      |> Enum.map(&resolve_nested_prop(&1, __CALLER__))

    quote do
      {:object, [unquote_splicing(fields)]}
    end
  end

  defmacro prop(name, type, opts \\ []) do
    resolved_type = resolve_contract_type(type, __CALLER__)
    doc = Keyword.get(opts, :doc) || inferred_field_doc(name, Keyword.get(opts, :source))

    quote do
      %Backfill.Contracts.Field{
        name: unquote(name),
        type: unquote(resolved_type),
        required: unquote(Keyword.get(opts, :required, false)),
        enum_values: unquote(Keyword.get(opts, :enum, nil)),
        label: unquote(Keyword.get(opts, :label, nil)),
        doc: unquote(doc)
      }
    end
  end

  # credo:disable-for-next-line Credo.Check.Refactor.CyclomaticComplexity
  defmacro __before_compile__(env) do
    # Fields are accumulated in reverse order, so we reverse them
    fields = Module.get_attribute(env.module, :contract_fields) |> Enum.reverse()
    validate_field_types!(fields)

    table_name = derive_table_name(env.module)
    object_name = derive_object_name(env.module)
    required_fields = Enum.filter(fields, & &1.required)
    identity_fields = Enum.filter(fields, & &1.identity)
    sortable_fields = Enum.filter(fields, & &1.sortable)
    portable_fields = Enum.reject(fields, &(&1.system or &1.computed))

    csv_headers = Enum.map(fields, fn f -> Atom.to_string(f.name) end)

    json_schema = build_object_schema(fields, reject_system?: true)

    quote do
      # ── Core field access ───────────────────────────────────────────

      @doc "All fields defined in this contract."
      def fields, do: unquote(Macro.escape(fields))

      @doc "Portable fields only (excludes system and computed)."
      def fields(:portable), do: unquote(Macro.escape(portable_fields))

      @doc "Fields that must be present for create."
      def required_fields, do: unquote(Macro.escape(required_fields))

      @doc "Fields used for upsert/identity matching."
      def identity_fields, do: unquote(Macro.escape(identity_fields))

      @doc "Fields that support sorting."
      def sortable_fields, do: unquote(Macro.escape(sortable_fields))

      @doc "CSV table name (pluralized snake_case)."
      def table_name, do: unquote(table_name)

      @doc "Singular object name for API responses (e.g. \"customer\")."
      def object_name, do: unquote(object_name)

      # ── CSV ─────────────────────────────────────────────────────────

      @doc "Ordered list of CSV column headers."
      def csv_headers, do: unquote(csv_headers)

      @doc """
      Serializes an Ash struct (or map) to a list of CSV cell strings.

      Returns values in the same order as `csv_headers/0`.
      """
      def to_csv_row(record) do
        Enum.map(fields(), fn field ->
          value = extract(record, field.name)
          if is_nil(value), do: "", else: unquote(Types).serialize(value)
        end)
      end

      @doc """
      Parses a CSV row map into a validated payload.

      The row map should have string keys matching `csv_headers/0`.
      Options:
        - `:connection_id` — defaults to "manual"
        - `:source_system` — defaults to "csv_upload"
      """
      def from_csv_row(row, opts \\ []) when is_map(row) do
        connection_id = Keyword.get(opts, :connection_id, "manual")
        source_system = Keyword.get(opts, :source_system, "csv_upload")

        result =
          fields()
          |> Enum.reduce(%{}, fn field, acc ->
            raw = Map.get(row, Atom.to_string(field.name))

            value =
              cond do
                field.system and field.name == :source_system -> source_system
                field.system and field.name == :connection_id -> connection_id
                field.system -> nil
                true -> raw
              end

            if is_nil(value) do
              acc
            else
              Map.put(acc, Atom.to_string(field.name), value)
            end
          end)

        validate(result)
      end

      # ── API / MCP ──────────────────────────────────────────────────

      @doc "JSON Schema map for MCP tool input schemas."
      def json_schema, do: unquote(Macro.escape(json_schema))

      @doc """
      Validates a map against this contract's field definitions.

      Accepts string or atom keys. Checks required fields are present and
      parses values to their expected types.

      Returns `{:ok, validated_map}` or `{:error, %{field => [errors]}}`.
      """
      def validate(params, opts \\ []) when is_map(params) do
        # Normalize to string keys
        params = normalize_keys(params)
        skip_enums = Keyword.get(opts, :skip_enums, false)
        skip_required = Keyword.get(opts, :skip_required, false)

        errors =
          if skip_required do
            %{}
          else
            required_fields()
            |> Enum.reduce(%{}, fn field, errs ->
              key = Atom.to_string(field.name)

              case Map.get(params, key) do
                nil -> Map.put(errs, key, ["can't be blank"])
                "" -> Map.put(errs, key, ["can't be blank"])
                _ -> errs
              end
            end)
          end

        # Parse and validate types
        {parsed, type_errors} =
          fields()
          |> Enum.reduce({%{}, errors}, fn field, {parsed, errs} ->
            key = Atom.to_string(field.name)
            raw = Map.get(params, key)

            if is_nil(raw) or raw == "" do
              case field.default do
                nil -> {parsed, errs}
                default -> {Map.put(parsed, key, default), errs}
              end
            else
              case parse_contract_field(field, raw) do
                {:ok, nil} ->
                  {parsed, errs}

                {:ok, value} ->
                  # Validate enum (skip for import/restore)
                  if !skip_enums && field.enum_values && is_binary(value) &&
                       value not in field.enum_values do
                    {parsed,
                     Map.put(errs, key, [
                       "must be one of: #{Enum.join(field.enum_values, ", ")}"
                     ])}
                  else
                    {Map.put(parsed, key, value), errs}
                  end

                {:error, reason} ->
                  {parsed, Map.put(errs, key, [reason])}
              end
            end
          end)

        if map_size(type_errors) == 0 do
          {:ok, parsed}
        else
          {:error, type_errors}
        end
      end

      @doc """
      Extracts and returns a field value from an Ash struct or map.

      Handles type-aware extraction: maps/arrays stay as-is (caller serializes),
      Decimals/DateTimes stay as-is. Returns nil for missing fields.

      When a field defines `source: :some_attr`, falls back to that attribute
      if the primary field name is not found on the struct.
      """
      def extract(record, field_name) when is_atom(field_name) do
        value =
          case record do
            %{^field_name => v} -> v
            map when is_map(map) -> Map.get(map, Atom.to_string(field_name))
            _ -> nil
          end

        case value do
          nil -> extract_source_fallback(record, field_name)
          v -> v
        end
      end

      defp extract_source_fallback(record, field_name) do
        case Enum.find(fields(), &(&1.name == field_name)) do
          %{source: source} when is_atom(source) and not is_nil(source) ->
            case record do
              %{^source => v} -> v
              map when is_map(map) -> Map.get(map, Atom.to_string(source))
              _ -> nil
            end

          _ ->
            nil
        end
      end

      @doc """
      Parses a raw value for the named field using its type definition.
      """
      def parse(field_name, raw_value) when is_atom(field_name) do
        case Enum.find(fields(), &(&1.name == field_name)) do
          nil -> {:error, "unknown field: #{field_name}"}
          field -> unquote(Types).parse(raw_value, field.type)
        end
      end

      # ── Web UI ─────────────────────────────────────────────────────

      @doc """
      Returns a column map for a single field, merged with UI overrides.

      ## Examples

          Customer.column(:name, default_visible: true)
          #=> %{id: "name", label: "Name", sortable: true, default_visible: true}

          Customer.column(:balance, width: "w-28", align: :right)
          #=> %{id: "balance", label: "Balance", sortable: true, width: "w-28", align: :right}
      """
      def column(field_name, ui_opts \\ []) when is_atom(field_name) do
        case Enum.find(fields(), &(&1.name == field_name)) do
          nil ->
            # Allow non-contract fields (e.g., :inserted_at from Ash resource)
            base = %{
              id: Atom.to_string(field_name),
              label: ui_opts[:label] || field_name |> Atom.to_string() |> humanize(),
              sortable: false
            }

            Map.merge(base, Map.new(ui_opts))

          %Field{} = field ->
            base = %{
              id: Atom.to_string(field.name),
              label: field.label || field.name |> Atom.to_string() |> humanize(),
              sortable: field.sortable
            }

            Map.merge(base, Map.new(ui_opts))
        end
      end

      @doc """
      Returns column maps for all displayable fields (excludes composite and system with no label).
      """
      def list_columns do
        fields()
        |> Enum.reject(fn f -> f.composite or (f.system and is_nil(f.label)) end)
        |> Enum.map(fn f ->
          %{
            id: Atom.to_string(f.name),
            label: f.label || f.name |> Atom.to_string() |> humanize(),
            sortable: f.sortable
          }
        end)
      end

      @doc """
      Sort options formatted for ListViewConfig: `[{\"Label\", \"field_name\"}, ...]`.
      """
      def sort_options do
        sortable_fields()
        |> Enum.map(fn f ->
          {f.label || f.name |> Atom.to_string() |> humanize(), Atom.to_string(f.name)}
        end)
      end

      @doc """
      Filter options for an enum field: `[{\"Label\", \"value\"}, ...]`.

      Returns `[]` if the field has no enum values.
      """
      def filter_options(field_name) when is_atom(field_name) do
        case Enum.find(fields(), &(&1.name == field_name)) do
          %Field{enum_values: values} when is_list(values) ->
            Enum.map(values, fn v -> {humanize(v), v} end)

          _ ->
            []
        end
      end

      # ── Private helpers ────────────────────────────────────────────

      defp parse_contract_field(%{name: name}, raw)
           when name in [:currency, :source_currency, :settlement_currency] do
        case unquote(MoneyCurrency).normalize_code(raw) do
          {:ok, code} -> {:ok, code}
          {:error, _error} -> {:error, "must be a supported ISO 4217 currency code"}
        end
      end

      defp parse_contract_field(field, raw), do: unquote(Types).parse(raw, field.type)

      defp normalize_keys(map) do
        Map.new(map, fn
          {k, v} when is_atom(k) -> {Atom.to_string(k), v}
          {k, v} -> {k, v}
        end)
      end

      defp humanize(str) when is_binary(str) do
        str
        |> String.replace("_", " ")
        |> String.split(" ")
        |> Enum.map_join(" ", &String.capitalize/1)
      end

      defp humanize(atom) when is_atom(atom), do: humanize(Atom.to_string(atom))
    end
  end

  # ── Compile-time helpers (called during @before_compile) ────────────

  defp derive_table_name(module) do
    singular =
      module
      |> Module.split()
      |> List.last()
      |> Macro.underscore()

    pluralize(singular)
  end

  defp derive_object_name(module) do
    module
    |> Module.split()
    |> List.last()
    |> Macro.underscore()
  end

  defp pluralize(word) do
    cond do
      String.ends_with?(word, "ss") ->
        word <> "es"

      String.ends_with?(word, "s") ->
        word <> "es"

      String.ends_with?(word, "y") and not String.ends_with?(word, "ey") ->
        String.slice(word, 0..-2//1) <> "ies"

      true ->
        word <> "s"
    end
  end

  defp build_object_schema(fields, opts \\ []) do
    reject_system? = Keyword.get(opts, :reject_system?, false)

    visible_fields =
      if reject_system? do
        Enum.reject(fields, & &1.system)
      else
        fields
      end

    properties =
      visible_fields
      |> Map.new(&build_property_entry/1)

    required =
      visible_fields
      |> Enum.filter(& &1.required)
      |> Enum.map(&Atom.to_string(&1.name))

    %{
      "type" => "object",
      "properties" => properties,
      "required" => required
    }
  end

  defp build_property_entry(field) do
    {field.name |> Atom.to_string(), build_field_schema(field)}
  end

  defp build_field_schema(field) do
    field.type
    |> build_type_schema()
    |> maybe_put_description(field)
    |> maybe_put_enum(field)
  end

  defp build_type_schema({:object, fields}) do
    build_object_schema(fields)
  end

  defp build_type_schema({:array, inner}) do
    %{
      "type" => "array",
      "items" => build_type_schema(inner)
    }
  end

  defp build_type_schema(type) do
    %{"type" => json_type(type)}
    |> maybe_put_format(type)
  end

  defp maybe_put_description(schema, field) do
    description = Map.get(field, :doc) || Map.get(field, :label)

    if description, do: Map.put(schema, "description", description), else: schema
  end

  defp inferred_field_doc(name, source) when is_atom(name) do
    cond do
      source == :source_id ->
        "Provider-native ID for this resource. Backfill stores this as source_id on the canonical record."

      Map.has_key?(@common_field_docs, name) ->
        Map.fetch!(@common_field_docs, name)

      account_reference?(name) ->
        "Backfill account identifier for a related account record. Use account_id for lookups; account_code is display-only when referring to general ledger accounts and may be absent."

      related_id_field?(name) ->
        name
        |> Atom.to_string()
        |> String.trim_trailing("_id")
        |> humanize_field_name()
        |> then(&"Identifier for the related #{&1} record.")

      true ->
        nil
    end
  end

  defp inferred_field_doc(_name, _source), do: nil

  defp account_reference?(name) when is_atom(name) do
    name
    |> Atom.to_string()
    |> String.ends_with?("account_id")
  end

  defp related_id_field?(name) when is_atom(name) do
    name
    |> Atom.to_string()
    |> String.ends_with?("_id")
  end

  defp humanize_field_name(value) do
    value
    |> String.replace("_", " ")
  end

  defp maybe_put_enum(schema, %{enum_values: values}) when is_list(values) do
    Map.put(schema, "enum", values)
  end

  defp maybe_put_enum(schema, _field), do: schema

  defp maybe_put_format(schema, :date), do: Map.put(schema, "format", "date")
  defp maybe_put_format(schema, :datetime), do: Map.put(schema, "format", "date-time")
  defp maybe_put_format(schema, :uuid), do: Map.put(schema, "format", "uuid")
  defp maybe_put_format(schema, _type), do: schema

  defp json_type(:string), do: "string"
  defp json_type(:uuid), do: "string"
  defp json_type(:decimal), do: "string"
  defp json_type(:integer), do: "integer"
  defp json_type(:boolean), do: "boolean"
  defp json_type(:date), do: "string"
  defp json_type(:datetime), do: "string"
  defp json_type(:map), do: "object"
  defp json_type({:array, _}), do: "array"

  defp block_to_expressions({:__block__, _meta, expressions}), do: expressions
  defp block_to_expressions(expression), do: [expression]

  defp resolve_nested_prop(expression, env) do
    case expand_contract_ast(expression, env) do
      {:%, _meta, [module_ast, {:%{}, _, _entries}]} = field_ast ->
        case Macro.expand(module_ast, env) do
          Field -> field_ast
          _module -> invalid_nested_prop!(expression)
        end

      other ->
        invalid_nested_prop!(other)
    end
  end

  defp resolve_contract_type(type_ast, env) do
    case expand_contract_ast(type_ast, env) do
      type when type in [:string, :uuid, :decimal, :integer, :boolean, :date, :datetime, :map] ->
        type

      {:@, _meta, [{_name, _, _context}]} = module_attribute ->
        module_attribute

      {:array, inner} ->
        {:array, resolve_contract_type(inner, env)}

      {:object, fields} when is_list(fields) ->
        {:object, Enum.map(fields, &resolve_nested_prop(&1, env))}

      other ->
        raise ArgumentError,
              "invalid contract type AST #{Macro.to_string(type_ast)}; expected a literal contract type, array_of/1, object/1, or a module attribute containing one, got: #{Macro.to_string(other)}"
    end
  end

  defp expand_contract_ast({:@, _meta, _} = ast, _env), do: ast

  defp expand_contract_ast(ast, env) do
    expanded = Macro.expand(ast, env)

    if expanded == ast do
      ast
    else
      expand_contract_ast(expanded, env)
    end
  end

  defp invalid_nested_prop!(expression) do
    raise ArgumentError,
          "object/1 only accepts prop/2 and prop/3 entries, got: #{Macro.to_string(expression)}"
  end

  defp validate_field_types!(fields) do
    Enum.each(fields, &validate_field_type!/1)
  end

  defp validate_field_type!(%Field{name: name, type: type}) do
    unless valid_contract_type?(type) do
      raise ArgumentError, "invalid resolved contract type for #{inspect(name)}: #{inspect(type)}"
    end
  end

  defp valid_contract_type?(type)
       when type in [:string, :uuid, :decimal, :integer, :boolean, :date, :datetime, :map],
       do: true

  defp valid_contract_type?({:array, inner}), do: valid_contract_type?(inner)

  defp valid_contract_type?({:object, fields}) when is_list(fields) do
    Enum.all?(fields, &match?(%Field{}, &1))
  end

  defp valid_contract_type?(_type), do: false
end
