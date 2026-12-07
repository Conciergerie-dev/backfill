# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Canonical.Shared.LineItemDetail do
  @moduledoc """
  Normalizes typed transaction line detail payloads.

  The flat line fields remain the compatibility surface. `detail` is the typed
  discriminator payload for consumers that need to distinguish item, discount,
  subtotal, and description-only rows without inferring from loose fields.
  """

  alias Backfill.Canonical.Document

  alias Backfill.Canonical.Shared.{
    DescriptionOnlyLineDetail,
    DiscountLineDetail,
    ItemLineDetail,
    SubTotalLineDetail
  }

  @type detail ::
          ItemLineDetail.t()
          | DiscountLineDetail.t()
          | SubTotalLineDetail.t()
          | DescriptionOnlyLineDetail.t()

  @doc """
  Builds the typed detail struct for a canonical line.
  """
  @spec from_line(map(), atom() | String.t() | nil) :: detail() | nil
  def from_line(line, line_type) when is_map(line) do
    case explicit_type(line) || normalize_type(line_type) || inferred_type(line) do
      "item" -> item_detail(line)
      "discount" -> discount_detail(line)
      "subtotal" -> subtotal_detail(line)
      "description_only" -> description_only_detail(line)
      _ -> nil
    end
  end

  def from_line(_line, _line_type), do: nil

  defp explicit_type(line) do
    case Document.get_field(line, :detail) do
      detail when is_map(detail) -> normalize_type(Document.get_field(detail, :type))
      _ -> nil
    end
  end

  defp inferred_type(line) do
    cond do
      present?(Document.get_field(line, :discount_amount)) -> "discount"
      item_line?(line) -> "item"
      true -> nil
    end
  end

  defp item_line?(line) do
    Enum.any?([:product_id, :item_id, :sku, :quantity, :unit_amount, :unit_price], fn field ->
      present?(Document.get_field(line, field))
    end)
  end

  defp item_detail(line) do
    detail = detail_map(line)

    %ItemLineDetail{
      item_id: first_value([{detail, :item_id}, {line, :product_id}, {line, :item_id}]),
      sku: first_value([{detail, :sku}, {line, :sku}]),
      quantity: first_decimal([{detail, :quantity}, {line, :quantity}]),
      unit_amount:
        first_decimal([{detail, :unit_amount}, {line, :unit_amount}, {line, :unit_price}]),
      account_id: first_value([{detail, :account_id}, {line, :account_id}]),
      class_id: first_value([{detail, :class_id}, {line, :class_id}]),
      location_id: first_value([{detail, :location_id}, {line, :location_id}]),
      product: first_value([{detail, :product}, {line, :product}]) || %{},
      metadata: first_value([{detail, :metadata}]) || %{}
    }
  end

  defp discount_detail(line) do
    detail = detail_map(line)

    %DiscountLineDetail{
      discount_amount:
        decimal_field(detail, :discount_amount) ||
          decimal_field(line, :discount_amount) ||
          decimal_field(line, :amount),
      discount_percent:
        decimal_field(detail, :discount_percent) ||
          decimal_field(line, :discount_percent),
      basis_amount:
        decimal_field(detail, :basis_amount) ||
          decimal_field(line, :basis_amount),
      metadata: Document.get_field(detail, :metadata) || %{}
    }
  end

  defp subtotal_detail(line) do
    detail = detail_map(line)

    %SubTotalLineDetail{
      subtotal_amount:
        decimal_field(detail, :subtotal_amount) ||
          decimal_field(line, :subtotal_amount) ||
          decimal_field(line, :amount),
      metadata: Document.get_field(detail, :metadata) || %{}
    }
  end

  defp description_only_detail(line) do
    detail = detail_map(line)

    %DescriptionOnlyLineDetail{
      metadata: Document.get_field(detail, :metadata) || %{}
    }
  end

  defp detail_map(line) do
    case Document.get_field(line, :detail) do
      detail when is_map(detail) -> detail
      _ -> %{}
    end
  end

  defp decimal_field(data, field) do
    case Document.get_field(data, field) do
      nil -> nil
      "" -> nil
      value -> Document.parse_decimal(value)
    end
  end

  defp first_decimal(fields) do
    fields
    |> first_value()
    |> case do
      nil -> nil
      value -> Document.parse_decimal(value)
    end
  end

  defp first_value(fields) do
    Enum.find_value(fields, fn {data, field} ->
      value = Document.get_field(data, field)
      if present?(value), do: value
    end)
  end

  defp normalize_type(value) when is_atom(value), do: normalize_type(Atom.to_string(value))
  defp normalize_type("product"), do: "item"
  defp normalize_type("service"), do: "item"
  defp normalize_type("line_item"), do: "item"
  defp normalize_type("item"), do: "item"
  defp normalize_type("discount"), do: "discount"
  defp normalize_type("subtotal"), do: "subtotal"
  defp normalize_type("sub_total"), do: "subtotal"
  defp normalize_type("description"), do: "description_only"
  defp normalize_type("description_only"), do: "description_only"
  defp normalize_type(_value), do: nil

  defp present?(nil), do: false
  defp present?(""), do: false
  defp present?(_value), do: true
end
