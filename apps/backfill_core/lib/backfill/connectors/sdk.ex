# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Connectors.SDK do
  @moduledoc """
  DSL for defining connector configuration schemas with clean, declarative syntax.

  Provides macros that generate `ConnectionConfig` behaviour implementations
  automatically, reducing boilerplate and improving readability. Also imports
  validation and HTTP helpers for cleaner connector implementations.

  ## Usage

      defmodule MyConnector do
        use Backfill.Connectors.SDK

        connection do
          field :api_key, :password, required: true, help: "Your API key"
          field :enabled, :boolean, default: true
        end

        def validate_connection(attrs) do
          attrs
          |> validate_required([:api_key])
          |> validate_format(:api_key, starts_with: "sk_")
          |> to_result()
        end

        def test_connection(conn) do
          conn
          |> require_field(:api_key, "API key required")
          |> get("https://api.example.com/test",
              auth: {:bearer, conn.api_key})
          |> extract_success(fn %{body: _body} -> "Connection successful" end)
          |> or_error(:unauthorized, "Invalid API key")
          |> or_error(:network, "Network error")
        end
      end

  ## Helper Modules

  When you `use Backfill.Connectors.SDK`, the following modules are auto-imported:

  - `Backfill.Connectors.SDK.Validation` - Validation helpers
  - `Backfill.Connectors.SDK.HTTP` - HTTP testing helpers

  See their documentation for available functions.

  ## Features

  - **Auto-generated labels**: Uses `Phoenix.Naming.humanize/1` to generate field labels
    - `:api_key` → "Api key"
    - `:webhook_secret` → "Webhook secret"
    - Override with explicit `label: "Custom Label"`

  - **Compile-time validation**: Invalid field types raise compilation errors

  - **Optional groups**: Only generated if `groups do...end` is used

  - **Cleaner syntax**: `field :key, :type, opts` instead of verbose maps

  ## Field Groups

  For complex connectors with many fields, organize into tabs or sections:

      groups do
        group :authentication, "Authentication",
          description: "OAuth credentials",
          order: 1

        group :sync_settings, "Sync Settings",
          order: 2
      end

      connection do
        field :client_id, :string, required: true, group: :authentication
        field :sync_frequency, :select, group: :sync_settings,
          options: [{"Hourly", "hourly"}, {"Daily", "daily"}]
      end

  ## Supported Field Types

  `:string`, `:text`, `:password`, `:boolean`, `:select`, `:url`,
  `:date`, `:datetime`, `:number`, `:json`, `:multiselect`

  ## Field Options

  - `label:` - Custom label (optional, auto-generated from key)
  - `required:` - Boolean (default: false)
  - `default:` - Default value
  - `placeholder:` - Placeholder text
  - `help:` or `help_text:` - Help text shown below field
  - `options:` - For `:select` and `:multiselect` - `[{"Label", "value"}]`
  - `validate:` - Custom validation function
  - `depends_on:` - Conditional display based on other field
  - `visible_if:` - Function for complex conditional display
  - `group:` - Field group key (must be defined in `groups do...end`)
  - `min:`, `max:` - For `:number` type

  ## Migration from Map-Based Schema

  **Before**:
  ```elixir
  @behaviour Backfill.Connectors.ConnectionConfig

  @impl true
  def connection_schema do
    [
      %{
        key: :api_key,
        label: "API Key",
        type: :password,
        required: true,
        help_text: "Your secret API key"
      }
    ]
  end
  ```

  **After**:
  ```elixir
  use Backfill.Connectors.SDK

  connection do
    field :api_key, :password,
      label: "API Key",  # Optional
      required: true,
      help: "Your secret API key"
  end
  ```
  """

  @supported_field_types ~w(string text password boolean select url date datetime number json multiselect)a
  @supported_field_opts ~w(
    label required default placeholder help help_text options validate depends_on visible_if group min max rows secret
  )a

  @doc false
  def validate_and_normalize_field_opts!(key, type, opts) when is_atom(key) and is_atom(type) do
    validate_unknown_opts!(key, opts)
    validate_function_capture_opts!(key, opts)

    opts =
      opts
      |> normalize_help_opts()
      |> normalize_select_options!(key, type)
      |> validate_rows_opt!(key, type)
      |> validate_secret_opt!(key)

    opts
  end

  defp validate_unknown_opts!(key, opts) do
    unknown =
      opts
      |> Keyword.keys()
      |> Enum.uniq()
      |> Enum.reject(&(&1 in @supported_field_opts))

    if unknown != [] do
      raise ArgumentError,
            "Unknown field option(s) #{inspect(unknown)} for field #{inspect(key)}"
    end
  end

  defp validate_function_capture_opts!(key, opts) do
    for opt_key <- [:validate, :visible_if] do
      fun = Keyword.get(opts, opt_key)

      cond do
        is_nil(fun) ->
          :ok

        is_function(fun) ->
          case :erlang.fun_info(fun, :type) do
            {:type, :external} ->
              :ok

            {:type, other} ->
              raise ArgumentError,
                    "#{inspect(opt_key)} for field #{inspect(key)} must be a remote capture like " <>
                      "`&__MODULE__.fun/1` or `&MyMod.fun/1` (got #{inspect(other)} function)"
          end

        true ->
          raise ArgumentError,
                "#{inspect(opt_key)} for field #{inspect(key)} must be a function capture"
      end
    end
  end

  defp normalize_help_opts(opts) do
    help_text = Keyword.get(opts, :help) || Keyword.get(opts, :help_text)

    opts
    |> Keyword.delete(:help)
    |> Keyword.put(:help_text, help_text)
  end

  defp normalize_select_options!(opts, key, type) do
    options = Keyword.get(opts, :options)

    cond do
      type in [:select, :multiselect] and is_nil(options) ->
        raise ArgumentError,
              "Field #{inspect(key)} of type #{inspect(type)} must define `options:`"

      type not in [:select, :multiselect] and not is_nil(options) ->
        raise ArgumentError,
              "Field #{inspect(key)} of type #{inspect(type)} does not support `options:`"

      type in [:select, :multiselect] ->
        Keyword.put(opts, :options, normalize_options_list!(options, key))

      true ->
        opts
    end
  end

  defp normalize_options_list!(options, key) when is_list(options) do
    Enum.map(options, fn
      {label, value} when is_binary(label) ->
        %{label: label, value: value}

      %{label: label, value: value} when is_binary(label) ->
        %{label: label, value: value}

      %{"label" => label, "value" => value} when is_binary(label) ->
        %{label: label, value: value}

      other ->
        raise ArgumentError,
              "Invalid option #{inspect(other)} for field #{inspect(key)}; expected {label, value} or %{label: ..., value: ...}"
    end)
  end

  defp normalize_options_list!(other, key) do
    raise ArgumentError,
          "Invalid `options:` for field #{inspect(key)}; expected list, got: #{inspect(other)}"
  end

  defp validate_rows_opt!(opts, key, type) do
    rows = Keyword.get(opts, :rows)

    cond do
      is_nil(rows) ->
        opts

      type != :text ->
        raise ArgumentError, "`rows:` is only supported for :text fields (#{inspect(key)})"

      is_integer(rows) and rows > 0 ->
        opts

      true ->
        raise ArgumentError, "`rows:` must be a positive integer (#{inspect(key)})"
    end
  end

  defp validate_secret_opt!(opts, key) do
    secret = Keyword.get(opts, :secret)

    cond do
      is_nil(secret) -> opts
      is_boolean(secret) -> opts
      true -> raise ArgumentError, "`secret:` must be boolean (#{inspect(key)})"
    end
  end

  @doc false
  defmacro __using__(_opts) do
    quote do
      @behaviour Backfill.Connectors.ConnectionConfig

      Module.register_attribute(__MODULE__, :connector_fields, accumulate: true)
      Module.register_attribute(__MODULE__, :connector_groups, accumulate: true)

      import Backfill.Connectors.SDK
      import Backfill.Connectors.SDK.Validation
      import Backfill.Connectors.SDK.HTTP

      @before_compile Backfill.Connectors.SDK
    end
  end

  @doc """
  Wraps connection field definitions.

  ## Example

      connection do
        field :api_key, :password, required: true
        field :enabled, :boolean, default: true
      end
  """
  defmacro connection(do: block) do
    quote do
      unquote(block)
    end
  end

  @doc """
  Wraps field group definitions.

  ## Example

      groups do
        group :authentication, "Authentication", order: 1
        group :advanced, "Advanced Options", order: 2
      end
  """
  defmacro groups(do: block) do
    quote do
      unquote(block)
    end
  end

  @doc """
  Defines a configuration field.

  ## Examples

      # Simple field with auto-generated label
      field :api_key, :password, required: true

      # Field with all options
      field :webhook_secret, :password,
        label: "Webhook Secret",  # Override auto-generated
        required: true,
        placeholder: "whsec_...",
        help: "From provider dashboard",
        validate: &validate_webhook/1

      # Select field
      field :environment, :select,
        options: [{"Production", "prod"}, {"Sandbox", "sandbox"}],
        default: "prod"

      # Grouped field
      field :client_id, :string,
        required: true,
        group: :authentication
  """
  defmacro field(key, type) do
    build_field(key, type, [])
  end

  defmacro field(key, type, opts) do
    build_field(key, type, opts)
  end

  defp build_field(key, type, opts) do
    # Get supported types at macro expansion time
    supported_types = @supported_field_types

    quote bind_quoted: [key: key, type: type, opts: opts, supported_types: supported_types] do
      # Validate type at compile time
      unless type in supported_types do
        raise ArgumentError, """
        Unsupported field type: #{inspect(type)} for field #{inspect(key)}

        Supported types: #{inspect(supported_types)}

        If you need a new field type, add it to ConnectionConfig behaviour first.
        """
      end

      opts = validate_and_normalize_field_opts!(key, type, opts)

      # Build field map with auto-generated label
      field_map =
        %{
          key: key,
          # Auto-generate label
          label:
            opts[:label] || Atom.to_string(key) |> String.replace("_", " ") |> String.capitalize(),
          type: type,
          required: Keyword.get(opts, :required, false),
          placeholder: opts[:placeholder],
          help_text: opts[:help_text],
          default: opts[:default],
          options: opts[:options],
          validate: opts[:validate],
          depends_on: opts[:depends_on],
          visible_if: opts[:visible_if],
          group: opts[:group],
          min: opts[:min],
          max: opts[:max],
          rows: opts[:rows],
          secret: opts[:secret]
        }
        |> Enum.reject(fn {_k, v} -> is_nil(v) end)
        |> Map.new()

      @connector_fields field_map
    end
  end

  @doc """
  Defines a field group for organizing fields into tabs or sections.

  ## Examples

      group :authentication, "Authentication"

      group :sync_settings, "Sync Settings",
        description: "Configure import frequency and date range",
        order: 2
  """
  defmacro group(key, label) do
    build_group(key, label, [])
  end

  defmacro group(key, label, opts) do
    build_group(key, label, opts)
  end

  defp build_group(key, label, opts) do
    quote bind_quoted: [key: key, label: label, opts: opts] do
      group_map =
        %{
          key: key,
          label: label,
          description: opts[:description],
          order: opts[:order]
        }
        |> Enum.reject(fn {_k, v} -> is_nil(v) end)
        |> Map.new()

      @connector_groups group_map
    end
  end

  @doc false
  defmacro __before_compile__(env) do
    fields = Module.get_attribute(env.module, :connector_fields) |> Enum.reverse()
    groups = Module.get_attribute(env.module, :connector_groups) |> Enum.reverse()

    # Validate: warn if fields reference undefined groups
    if groups != [] do
      group_keys = Enum.map(groups, & &1.key) |> MapSet.new()

      fields_with_invalid_groups =
        Enum.filter(fields, fn f ->
          f[:group] && f[:group] not in group_keys
        end)

      if fields_with_invalid_groups != [] do
        field_keys = Enum.map(fields_with_invalid_groups, & &1.key)

        IO.warn(
          """
          Fields #{inspect(field_keys)} reference undefined groups.

          Defined groups: #{inspect(MapSet.to_list(group_keys))}

          Add group definitions or remove group references from fields.
          """,
          Macro.Env.stacktrace(env)
        )
      end
    end

    # Validate: warn if duplicate field keys
    field_keys = Enum.map(fields, & &1.key)
    duplicate_fields = field_keys -- Enum.uniq(field_keys)

    if duplicate_fields != [] do
      IO.warn(
        "Duplicate field keys found: #{inspect(Enum.uniq(duplicate_fields))}",
        Macro.Env.stacktrace(env)
      )
    end

    # Validate: warn if duplicate group keys
    group_keys = Enum.map(groups, & &1.key)
    duplicate_groups = group_keys -- Enum.uniq(group_keys)

    if duplicate_groups != [] do
      IO.warn(
        "Duplicate group keys found: #{inspect(Enum.uniq(duplicate_groups))}",
        Macro.Env.stacktrace(env)
      )
    end

    # Generate connection_schema/0 callback
    schema_impl =
      quote do
        @impl Backfill.Connectors.ConnectionConfig
        def connection_schema do
          unquote(Macro.escape(fields))
        end
      end

    # Only generate field_groups/0 if groups are defined
    groups_impl =
      if groups != [] do
        quote do
          @impl Backfill.Connectors.ConnectionConfig
          def field_groups do
            unquote(Macro.escape(groups))
          end
        end
      else
        # Don't implement the callback - let it remain optional
        nil
      end

    [schema_impl, groups_impl]
    |> Enum.reject(&is_nil/1)
  end
end
