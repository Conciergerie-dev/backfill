# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.CodeMetrics do
  @moduledoc false

  @helper_prefixes ~w(maybe_ normalize_ project_ compact_ serialize_ build_ load_ parse_ stringify_ humanize_)
  @normalization_helper_prefixes ~w(normalize_ stringify_ humanize_ compact_ serialize_)
  @generic_normalization_names ~w(normalize stringify humanize compact serialize)

  def helper_prefixes, do: @helper_prefixes
  def normalization_helper_prefixes, do: @normalization_helper_prefixes

  def helper_prefix(name) do
    function_name = normalize_name(name)
    Enum.find(@helper_prefixes, &String.starts_with?(function_name, &1))
  end

  def normalization_helper?(name) do
    function_name = normalize_name(name)

    function_name in @generic_normalization_names or
      Enum.any?(@normalization_helper_prefixes, &String.starts_with?(function_name, &1))
  end

  def exact_generic_normalization_name?(name) do
    normalize_name(name) in @generic_normalization_names
  end

  def normalization_helper_family(name) do
    function_name = normalize_name(name)

    cond do
      function_name in @generic_normalization_names ->
        function_name

      true ->
        case Enum.find(@normalization_helper_prefixes, &String.starts_with?(function_name, &1)) do
          nil -> nil
          prefix -> String.trim_trailing(prefix, "_")
        end
    end
  end

  def normalization_utility_file?(path) when is_binary(path) do
    String.contains?(path, "/helpers/") or
      String.ends_with?(path, "/contracts/schema.ex") or
      String.ends_with?(path, "/contracts/projection.ex") or
      Enum.any?(
        ~w(/params.ex /types.ex /normalizer.ex /serializer.ex /formatter.ex /code_metrics.ex /module_metrics.ex),
        &String.ends_with?(path, &1)
      )
  end

  def request_helper?(name) do
    function_name = normalize_name(name)

    String.starts_with?(function_name, "normalize_") or
      String.starts_with?(function_name, "parse_") or
      String.starts_with?(function_name, "maybe_put_") or
      (String.starts_with?(function_name, "maybe_") and not query_named?(function_name))
  end

  def query_helper?(name) do
    function_name = normalize_name(name)

    String.starts_with?(function_name, "build_") or
      String.starts_with?(function_name, "load_") or
      String.starts_with?(function_name, "filter_") or
      query_named?(function_name)
  end

  def response_helper?(name) do
    function_name = normalize_name(name)

    String.starts_with?(function_name, "project_") or
      String.starts_with?(function_name, "serialize_") or
      String.starts_with?(function_name, "compact_")
  end

  def mixed_concerns?(helpers, accessor \\ fn helper -> helper end)

  def mixed_concerns?(helpers, accessor) when is_function(accessor, 1) do
    Enum.any?(helpers, &request_helper?(accessor.(&1))) and
      Enum.any?(helpers, &query_helper?(accessor.(&1))) and
      Enum.any?(helpers, &response_helper?(accessor.(&1)))
  end

  def query_named?(function_name) when is_binary(function_name) do
    String.starts_with?(function_name, "maybe_filter_") or
      String.starts_with?(function_name, "maybe_build_") or
      String.starts_with?(function_name, "maybe_load_")
  end

  defp normalize_name(name) when is_atom(name), do: Atom.to_string(name)
  defp normalize_name(name) when is_binary(name), do: name
end
