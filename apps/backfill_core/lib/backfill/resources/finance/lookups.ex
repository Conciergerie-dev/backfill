# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.Finance.Lookups do
  @moduledoc """
  Shared lookup and resolution helpers used across finance resource modules.
  """
  alias Backfill.Resources.Finance.{Class, Location}

  require Ash.Query

  # --- Entity Resolution ---

  @doc """
  Resolves a vendor identifier to a UUID.

  Passes through UUIDs directly, looks up by name/source_id for other strings.
  """
  def resolve_vendor_id(_tenant_id, nil), do: nil
  def resolve_vendor_id(_tenant_id, ""), do: nil

  def resolve_vendor_id(tenant_id, vendor_id) when is_binary(vendor_id) do
    if uuid?(vendor_id) do
      vendor_id
    else
      find_vendor(tenant_id, vendor_id)
    end
  end

  def resolve_vendor_id(_tenant_id, vendor_id), do: vendor_id

  @doc """
  Finds a vendor by name or source_id within a tenant. Returns the UUID or nil.
  """
  def find_vendor(tenant_id, name_or_source_id) when is_binary(name_or_source_id) do
    case Backfill.Resources.Finance.Vendor
         |> Ash.Query.filter(name == ^name_or_source_id or source_id == ^name_or_source_id)
         |> Ash.read_one(tenant: tenant_id, authorize?: false) do
      {:ok, %{id: id}} -> id
      _ -> nil
    end
  end

  def find_vendor(_, _), do: nil

  @doc """
  Finds a customer by name or source_id within a tenant. Returns the UUID or nil.
  """
  def find_customer(tenant_id, name_or_source_id) when is_binary(name_or_source_id) do
    case Backfill.Resources.Finance.Customer
         |> Ash.Query.filter(name == ^name_or_source_id or source_id == ^name_or_source_id)
         |> Ash.read_one(tenant: tenant_id, authorize?: false) do
      {:ok, %{id: id}} -> id
      _ -> nil
    end
  end

  def find_customer(_, _), do: nil

  @doc """
  Resolves line-level class/location references and maintains the legacy dimensions mirror.

  Explicit `class_id` / `location_id` values are strict: they must resolve to a
  tenant Class/Location by UUID, source_id, name, or fully-qualified name. Legacy
  `dimensions["class"]` / `dimensions["location"]` values resolve
  opportunistically and remain free-form when no matching record exists.
  """
  def resolve_line_segments(tenant_id, lines) when is_list(lines) do
    Enum.reduce_while(lines, {:ok, []}, fn line, {:ok, resolved} ->
      case resolve_line_segments(tenant_id, line) do
        {:ok, line} -> {:cont, {:ok, [line | resolved]}}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
    |> case do
      {:ok, resolved} -> {:ok, Enum.reverse(resolved)}
      error -> error
    end
  end

  def resolve_line_segments(tenant_id, line) when is_map(line) do
    line = if Map.has_key?(line, :__struct__), do: Map.from_struct(line), else: line

    case resolve_line_segment(tenant_id, line, :class_id, "class", Class) do
      {:ok, line} -> resolve_line_segment(tenant_id, line, :location_id, "location", Location)
      {:error, reason} -> {:error, reason}
    end
  end

  def resolve_line_segments(_tenant_id, line), do: {:ok, line}

  # --- UUID Check ---

  @doc """
  Returns true if the given string is a valid UUID.
  """
  def uuid?(value) when is_binary(value) do
    case Ecto.UUID.cast(value) do
      {:ok, _} -> true
      :error -> false
    end
  end

  def uuid?(_), do: false

  defp resolve_line_segment(tenant_id, line, field, dimension_key, resource) do
    dimensions = line_dimensions(line)
    explicit_ref = line_value(line, field)
    dimension_ref = Map.get(dimensions, dimension_key)
    strict? = present?(explicit_ref)
    ref = if strict?, do: explicit_ref, else: dimension_ref

    case resolve_segment_ref(resource, tenant_id, ref) do
      {:ok, nil} ->
        {:ok, line}

      {:ok, segment} ->
        line =
          line
          |> put_line_value(field, to_string(segment.id))
          |> put_line_value(
            :dimensions,
            Map.put(dimensions, dimension_key, segment_display(segment))
          )

        {:ok, line}

      {:error, reason} when strict? ->
        {:error, {:invalid_line_segment, field, explicit_ref, reason}}

      {:error, _reason} ->
        {:ok, line}
    end
  end

  defp resolve_segment_ref(_resource, _tenant_id, ref) when ref in [nil, ""], do: {:ok, nil}

  defp resolve_segment_ref(resource, tenant_id, ref) when is_binary(ref) do
    ref = String.trim(ref)

    if ref == "" do
      {:ok, nil}
    else
      resource
      |> segment_ref_query(ref)
      |> Ash.read(tenant: tenant_id, authorize?: false)
      |> resolve_segment_read()
    end
  end

  defp resolve_segment_ref(_resource, _tenant_id, _ref), do: {:error, :invalid_ref}

  defp segment_ref_query(resource, ref) do
    resource
    |> segment_ref_filter(ref)
    |> Ash.Query.limit(2)
  end

  defp segment_ref_filter(resource, ref) do
    if uuid?(ref) do
      Ash.Query.filter(
        resource,
        id == ^ref or source_id == ^ref or name == ^ref or fully_qualified_name == ^ref
      )
    else
      Ash.Query.filter(
        resource,
        source_id == ^ref or name == ^ref or fully_qualified_name == ^ref
      )
    end
  end

  defp resolve_segment_read(result) do
    case result do
      {:ok, []} -> {:error, :not_found}
      {:ok, [segment]} -> {:ok, segment}
      {:ok, [_first, _second | _]} -> {:error, :ambiguous}
      {:error, reason} -> {:error, reason}
    end
  end

  defp line_dimensions(line) do
    case line_value(line, :dimensions) do
      dimensions when is_map(dimensions) -> dimensions
      _ -> %{}
    end
  end

  defp line_value(line, field), do: Map.get(line, field) || Map.get(line, to_string(field))

  defp put_line_value(line, field, value) do
    line
    |> Map.delete(to_string(field))
    |> Map.put(field, value)
  end

  defp present?(value) when is_binary(value), do: String.trim(value) != ""
  defp present?(nil), do: false
  defp present?(_value), do: true

  defp segment_display(%{fully_qualified_name: name}) when is_binary(name) and name != "",
    do: name

  defp segment_display(%{name: name}) when is_binary(name), do: name
  defp segment_display(segment), do: to_string(segment.id)

  # --- Address Validation ---

  @doc """
  Checks if an address map contains at least one meaningful field (line1, city, or state).
  """
  def address_present?(nil), do: false
  def address_present?(addr) when addr == %{}, do: false

  def address_present?(addr) when is_map(addr) do
    Enum.any?(["line1", "city", "state", :line1, :city, :state], fn key ->
      val = Map.get(addr, key)
      is_binary(val) and val != ""
    end)
  end

  def address_present?(_), do: false

  # --- Status Mapping ---

  @doc """
  Maps incoming status strings to application_status atoms.
  """
  def map_application_status(nil), do: :open
  def map_application_status("open"), do: :open
  def map_application_status("partially_applied"), do: :partially_applied
  def map_application_status("applied"), do: :applied
  def map_application_status(_), do: :open
end
