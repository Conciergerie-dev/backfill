# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Connectors.SDK.Validation do
  @moduledoc """
  Chainable validation helpers for connector configurations.

  Returns field-level errors for UI highlighting. Handles both
  atom and string keys for flexibility across different contexts.

  ## Field-Level Errors

  Instead of returning concatenated error strings, this module returns
  a map of field-specific errors that UIs can use to highlight exact fields:

      # Old approach
      {:error, "Webhook secret is required; API key must start with 'sk_'"}

      # New approach (field-level)
      {:error, %{webhook_secret: "is required", api_key: "must start with 'sk_'"}}

  ## Atom and String Key Support

  Works with both atom keys (from `test_connection/1`) and string keys
  (from LiveView forms and API payloads):

      # From test_connection (atom keys)
      %{api_key: "sk_123", url: "https://api.example.com"}

      # From LiveView form (string keys)
      %{"api_key" => "sk_123", "url" => "https://api.example.com"}

  ## Usage

      def validate_connection(attrs) do
        import Backfill.Connectors.SDK.Validation

        attrs
        |> validate_required([:api_key, :url])
        |> validate_format(:api_key, starts_with: "sk_")
        |> validate_url(:url)
        |> to_result()
      end

      # Returns:
      # :ok
      # or
      # {:error, %{api_key: "must start with 'sk_'", url: "is required"}}

  ## Validation Chain

  Validations are chainable and accumulate errors:

      attrs
      |> validate_required([:field1, :field2])    # Check both required
      |> validate_format(:field1, starts_with: "x")  # Additional validation
      |> validate_url(:field3, allow_blank: true)    # Conditional validation
      |> to_result()                                   # Convert to :ok | {:error, map}

  """

  @type validation :: {map(), error_map()}
  @type field :: atom() | String.t()
  @type error_map :: %{atom() => String.t()}

  @doc """
  Validates that required fields are present and non-empty.

  ## Examples

      validate_required(%{"api_key" => ""}, [:api_key])
      # => {%{"api_key" => ""}, %{api_key: "is required"}}

      validate_required(%{api_key: "sk_123"}, [:api_key])
      # => {%{api_key: "sk_123"}, %{}}
  """
  @spec validate_required(map(), [field()]) :: validation()
  def validate_required(attrs, fields) when is_map(attrs) and is_list(fields) do
    errors =
      Enum.reduce(fields, %{}, fn field, acc ->
        value = get_field(attrs, field)

        if is_nil(value) || value == "" do
          Map.put(acc, normalize_field(field), "is required")
        else
          acc
        end
      end)

    {attrs, errors}
  end

  @doc """
  Validates field format with various options.

  ## Options

  - `:starts_with` - String must start with prefix
  - `:ends_with` - String must end with suffix
  - `:matches` - String must match regex
  - `:min_length` - Minimum string length
  - `:max_length` - Maximum string length
  - `:allow_blank` - Skip validation if nil or empty (default: false)
  - `:message` - Custom error message

  ## Examples

      # Prefix validation
      validate_format(attrs, :api_key, starts_with: "sk_")

      # Regex validation
      validate_format(attrs, :email, matches: ~r/@/, message: "must be valid email")

      # Optional field
      validate_format(attrs, :account_id, starts_with: "acct_", allow_blank: true)

      # Length validation
      validate_format(attrs, :password, min_length: 8)
  """
  @spec validate_format(validation(), field(), keyword()) :: validation()
  def validate_format({attrs, errors}, field, opts) do
    value = get_field(attrs, field)
    field_atom = normalize_field(field)

    # Skip if allow_blank and value is blank
    if opts[:allow_blank] && blank?(value) do
      {attrs, errors}
    else
      case check_format(value, opts) do
        :ok ->
          {attrs, errors}

        {:error, message} ->
          {attrs, Map.put(errors, field_atom, message)}
      end
    end
  end

  @doc """
  Validates URL format.

  ## Options

  - `:schemes` - Allowed schemes (default: ["http", "https"])
  - `:require_host` - Must have hostname (default: true)
  - `:allow_blank` - Skip if blank
  - `:message` - Custom error message

  ## Examples

      validate_url(attrs, :store_url)
      validate_url(attrs, :webhook_url, schemes: ["https"])
      validate_url(attrs, :optional_url, allow_blank: true)
  """
  @spec validate_url(validation(), field(), keyword()) :: validation()
  def validate_url({attrs, errors}, field, opts \\ []) do
    value = get_field(attrs, field)
    field_atom = normalize_field(field)

    if opts[:allow_blank] && blank?(value) do
      {attrs, errors}
    else
      case check_url_format(value, opts) do
        :ok -> {attrs, errors}
        {:error, message} -> {attrs, Map.put(errors, field_atom, message)}
      end
    end
  end

  defp check_url_format(value, opts) do
    case URI.parse(to_string(value || "")) do
      %URI{scheme: scheme, host: host} when not is_nil(scheme) and not is_nil(host) ->
        validate_url_scheme(scheme, opts)

      _ ->
        {:error, opts[:message] || "must be a valid URL"}
    end
  end

  defp validate_url_scheme(scheme, opts) do
    schemes = opts[:schemes] || ["http", "https"]

    if scheme in schemes do
      :ok
    else
      {:error, opts[:message] || "must use #{Enum.join(schemes, " or ")} protocol"}
    end
  end

  @doc """
  Validates email format.

  ## Options

  - `:allow_blank` - Skip if blank
  - `:message` - Custom error message

  ## Examples

      validate_email(attrs, :notification_email)
      validate_email(attrs, :optional_email, allow_blank: true)
  """
  @spec validate_email(validation(), field(), keyword()) :: validation()
  def validate_email({attrs, errors}, field, opts \\ []) do
    value = get_field(attrs, field)
    field_atom = normalize_field(field)

    if opts[:allow_blank] && blank?(value) do
      {attrs, errors}
    else
      # Simple email regex - not RFC compliant but catches obvious issues
      email_regex = ~r/^[^\s@]+@[^\s@]+\.[^\s@]+$/

      if is_binary(value) && Regex.match?(email_regex, value) do
        {attrs, errors}
      else
        message = opts[:message] || "must be a valid email address"
        {attrs, Map.put(errors, field_atom, message)}
      end
    end
  end

  @doc """
  Validates value is in allowed list.

  ## Options

  - `:message` - Custom error message
  - `:allow_blank` - Skip if blank

  ## Examples

      validate_inclusion(attrs, :environment, ["production", "sandbox"])
      validate_inclusion(attrs, :region, ["us", "eu", "ap"])
  """
  @spec validate_inclusion(validation(), field(), [any()], keyword()) :: validation()
  def validate_inclusion({attrs, errors}, field, allowed_values, opts \\ []) do
    value = get_field(attrs, field)
    field_atom = normalize_field(field)

    if opts[:allow_blank] && blank?(value) do
      {attrs, errors}
    else
      if value in allowed_values do
        {attrs, errors}
      else
        values_str = Enum.map_join(allowed_values, ", ", &inspect/1)
        message = opts[:message] || "must be one of: #{values_str}"
        {attrs, Map.put(errors, field_atom, message)}
      end
    end
  end

  @doc """
  Validates string length.

  ## Options

  - `:min` - Minimum length
  - `:max` - Maximum length
  - `:is` - Exact length
  - `:allow_blank` - Skip if blank
  - `:message` - Custom error message

  ## Examples

      validate_length(attrs, :password, min: 8)
      validate_length(attrs, :code, is: 6)
      validate_length(attrs, :description, max: 500)
  """
  @spec validate_length(validation(), field(), keyword()) :: validation()
  def validate_length({attrs, errors}, field, opts) do
    value = get_field(attrs, field)
    field_atom = normalize_field(field)

    if opts[:allow_blank] && blank?(value) do
      {attrs, errors}
    else
      value_str = to_string(value || "")
      length = String.length(value_str)
      error_message = check_length_constraints(length, opts)

      if error_message do
        {attrs, Map.put(errors, field_atom, error_message)}
      else
        {attrs, errors}
      end
    end
  end

  defp check_length_constraints(length, opts) do
    cond do
      min = opts[:min] -> check_min_length(length, min, opts[:message])
      max = opts[:max] -> check_max_length(length, max, opts[:message])
      exact = opts[:is] -> check_exact_length(length, exact, opts[:message])
      true -> nil
    end
  end

  defp check_min_length(length, min, message) do
    if length >= min, do: nil, else: message || "must be at least #{min} characters"
  end

  defp check_max_length(length, max, message) do
    if length <= max, do: nil, else: message || "must be at most #{max} characters"
  end

  defp check_exact_length(length, exact, message) do
    if length == exact, do: nil, else: message || "must be exactly #{exact} characters"
  end

  @doc """
  Converts validation chain to result tuple.

  Returns `:ok` if no errors, `{:error, error_map}` otherwise.

  ## Examples

      {attrs, %{}} |> to_result()
      # => :ok

      {attrs, %{api_key: "is required"}} |> to_result()
      # => {:error, %{api_key: "is required"}}
  """
  @spec to_result(validation()) :: :ok | {:error, error_map()}
  def to_result({_attrs, errors}) when map_size(errors) == 0, do: :ok
  def to_result({_attrs, errors}), do: {:error, errors}

  # Private helper functions

  @doc false
  def get_field(attrs, field) when is_atom(field) do
    Map.get(attrs, field) || Map.get(attrs, Atom.to_string(field))
  end

  def get_field(attrs, field) when is_binary(field) do
    Map.get(attrs, field) || Map.get(attrs, String.to_existing_atom(field))
  rescue
    ArgumentError -> Map.get(attrs, field)
  end

  @doc false
  def normalize_field(field) when is_atom(field), do: field

  def normalize_field(field) when is_binary(field) do
    String.to_existing_atom(field)
  rescue
    ArgumentError -> String.to_atom(field)
  end

  defp blank?(nil), do: true
  defp blank?(""), do: true
  defp blank?(_), do: false

  defp check_format(value, opts) do
    value_str = to_string(value || "")

    cond do
      prefix = opts[:starts_with] -> validate_prefix(value_str, prefix, opts[:message])
      suffix = opts[:ends_with] -> validate_suffix(value_str, suffix, opts[:message])
      regex = opts[:matches] -> validate_regex(value_str, regex, opts[:message])
      min = opts[:min_length] -> validate_min_length(value_str, min, opts[:message])
      max = opts[:max_length] -> validate_max_length(value_str, max, opts[:message])
      true -> :ok
    end
  end

  defp validate_prefix(value, prefix, message) do
    if String.starts_with?(value, prefix) do
      :ok
    else
      {:error, message || "must start with '#{prefix}'"}
    end
  end

  defp validate_suffix(value, suffix, message) do
    if String.ends_with?(value, suffix) do
      :ok
    else
      {:error, message || "must end with '#{suffix}'"}
    end
  end

  defp validate_regex(value, regex, message) do
    if Regex.match?(regex, value) do
      :ok
    else
      {:error, message || "has invalid format"}
    end
  end

  defp validate_min_length(value, min, message) do
    if String.length(value) >= min do
      :ok
    else
      {:error, message || "must be at least #{min} characters"}
    end
  end

  defp validate_max_length(value, max, message) do
    if String.length(value) <= max do
      :ok
    else
      {:error, message || "must be at most #{max} characters"}
    end
  end
end
