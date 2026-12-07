# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Canonical.Document do
  @moduledoc """
  Shared helpers and behaviours for canonical document structs.
  """

  alias Backfill.Canonical.Shared.LineItemDetail
  alias Decimal, as: D

  @type payload_map :: map()

  @callback from_payload(term()) :: struct()

  @doc """
  Converts canonical structs into serialization-friendly maps by walking nested
  structs/values and normalizing Date/Decimal fields.
  """
  @spec to_serializable_map(struct()) :: payload_map()
  def to_serializable_map(%_{} = struct) do
    struct
    |> Map.from_struct()
    |> deep_convert()
  end

  @doc """
  Parses arbitrary numeric input into a Decimal, defaulting to zero.
  """
  @spec parse_decimal(term()) :: D.t()
  def parse_decimal(%D{} = value), do: D.normalize(value)
  def parse_decimal(value) when is_integer(value), do: D.new(value)

  def parse_decimal(value) when is_float(value) do
    value
    |> :erlang.float_to_binary([:compact, decimals: 6])
    |> D.new()
  end

  def parse_decimal(value) when is_binary(value), do: D.new(value)
  def parse_decimal(_), do: D.new(0)

  @doc """
  Convenience for conditionally putting values into a map.

  Delegates to `Backfill.MapUtils.maybe_put/3`.
  """
  defdelegate maybe_put(map, key, value), to: Backfill.MapUtils

  @doc """
  Gets a field from a map, supporting both string and atom keys.
  Returns the first non-nil value found.
  """
  @spec get_field(map(), atom() | binary(), term()) :: term()
  def get_field(data, key, default \\ nil) when is_map(data) do
    atom_key = if is_atom(key), do: key, else: String.to_existing_atom(key)
    string_key = to_string(key)
    Map.get(data, string_key) || Map.get(data, atom_key) || default
  rescue
    ArgumentError -> Map.get(data, to_string(key)) || default
  end

  @doc """
  Normalizes line-scoped tax detail rows into the canonical detail shape.
  """
  @spec normalize_tax_details(term()) :: [map()]
  def normalize_tax_details(details) when is_list(details) do
    details
    |> Enum.with_index(1)
    |> Enum.map(fn {detail, idx} -> normalize_tax_detail(detail, idx) end)
    |> Enum.reject(&is_nil/1)
  end

  def normalize_tax_details(details) when is_map(details) do
    details
    |> Enum.sort_by(fn {key, _value} ->
      case Integer.parse(to_string(key)) do
        {index, ""} -> {0, index}
        _ -> {1, to_string(key)}
      end
    end)
    |> Enum.map(fn {_key, detail} -> detail end)
    |> normalize_tax_details()
  end

  def normalize_tax_details(_details), do: []

  @doc """
  Normalizes a transaction line's typed discriminator detail.
  """
  @spec line_detail(map(), atom() | String.t() | nil) :: LineItemDetail.detail() | nil
  defdelegate line_detail(line, line_type), to: LineItemDetail, as: :from_line

  @doc """
  Normalizes an address map, supporting both string and atom keys.
  Reduces cyclomatic complexity by using get_field helper.
  """
  @spec normalize_address(map() | nil) :: map() | nil
  def normalize_address(nil), do: nil

  def normalize_address(address) when is_map(address) do
    %{
      name: get_field(address, :name),
      attention: get_field(address, :attention),
      address_line_1: get_field(address, :address_line_1) || get_field(address, :line1),
      address_line_2: get_field(address, :address_line_2) || get_field(address, :line2),
      city: get_field(address, :city),
      state: get_field(address, :state),
      postal_code: get_field(address, :postal_code),
      country: get_field(address, :country)
    }
  end

  defp deep_convert(%D{} = decimal), do: D.to_string(decimal, :normal)
  defp deep_convert(%DateTime{} = dt), do: DateTime.to_iso8601(dt)
  defp deep_convert(%NaiveDateTime{} = dt), do: NaiveDateTime.to_iso8601(dt)
  defp deep_convert(%Date{} = date), do: Date.to_iso8601(date)
  defp deep_convert(%Time{} = time), do: Time.to_iso8601(time)
  defp deep_convert(nil), do: nil
  defp deep_convert(true), do: true
  defp deep_convert(false), do: false
  defp deep_convert(value) when is_atom(value), do: Atom.to_string(value)

  defp deep_convert(%{__struct__: _} = value) do
    value
    |> Map.from_struct()
    |> deep_convert()
  end

  defp deep_convert(map) when is_map(map) do
    map
    |> Enum.reject(fn {_k, v} -> is_nil(v) end)
    |> Map.new(fn {key, value} -> {to_string(key), deep_convert(value)} end)
  end

  defp deep_convert(list) when is_list(list), do: Enum.map(list, &deep_convert/1)
  defp deep_convert(value), do: value

  defp normalize_tax_detail(detail, idx) when is_map(detail) do
    tax_amount = get_field(detail, :tax_amount) || get_field(detail, :amount)

    %{}
    |> maybe_put("tax_detail_ref", tax_detail_ref(detail, idx))
    |> maybe_put("tax_name", get_field(detail, :tax_name) || get_field(detail, :description))
    |> maybe_put("tax_type", get_field(detail, :tax_type))
    |> maybe_put("tax_code", get_field(detail, :tax_code))
    |> maybe_put("jurisdiction_name", jurisdiction_name(detail))
    |> maybe_put("jurisdiction_code", get_field(detail, :jurisdiction_code))
    |> maybe_put("jurisdiction_level", get_field(detail, :jurisdiction_level))
    |> maybe_put("rate", decimal_or_nil(get_field(detail, :rate)))
    |> maybe_put("taxable_amount", decimal_or_nil(get_field(detail, :taxable_amount)))
    |> maybe_put("tax_amount", decimal_or_nil(tax_amount))
    |> Map.put("amount_includes_tax", tax_detail_inclusive?(detail))
    |> maybe_put("provider_key", get_field(detail, :provider_key))
    |> maybe_put("provider_tax_rate_ref", provider_tax_rate_ref(detail))
    |> maybe_put("provider_detail_ref", get_field(detail, :provider_detail_ref))
    |> maybe_put("taxability_reason", get_field(detail, :taxability_reason))
    |> maybe_put("ship_to_ref", get_field(detail, :ship_to_ref))
    |> maybe_put("ship_from_ref", get_field(detail, :ship_from_ref))
    |> maybe_put("fulfillment_ref", get_field(detail, :fulfillment_ref))
    |> maybe_put("allocation_ref", get_field(detail, :allocation_ref))
    |> maybe_put("metadata", get_field(detail, :metadata, %{}))
  end

  defp normalize_tax_detail(_detail, _idx), do: nil

  defp tax_detail_ref(detail, idx) do
    get_field(detail, :tax_detail_ref) ||
      get_field(detail, :provider_detail_ref) ||
      provider_tax_rate_ref(detail) ||
      "tax_detail_#{idx}"
  end

  defp jurisdiction_name(detail) do
    get_field(detail, :jurisdiction_name) || get_field(detail, :jurisdiction)
  end

  defp provider_tax_rate_ref(detail) do
    get_field(detail, :provider_tax_rate_ref) || get_field(detail, :tax_rate_id)
  end

  defp tax_detail_inclusive?(detail) do
    case get_field(detail, :amount_includes_tax) do
      value when is_boolean(value) ->
        value

      _ ->
        get_field(detail, :inclusive) == true || get_field(detail, :tax_behavior) == "inclusive"
    end
  end

  defp decimal_or_nil(nil), do: nil
  defp decimal_or_nil(""), do: nil
  defp decimal_or_nil(%D{} = value), do: value
  defp decimal_or_nil(value), do: parse_decimal(value)
end
