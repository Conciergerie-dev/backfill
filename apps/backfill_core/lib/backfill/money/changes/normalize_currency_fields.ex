# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Money.Changes.NormalizeCurrencyFields do
  @moduledoc "Normalizes and validates named ISO currency attributes."
  use Ash.Resource.Change

  alias Ash.Changeset
  alias Backfill.Money.Currency

  @impl true
  def change(changeset, opts, _context) do
    Enum.reduce(opts[:fields] || [:currency], changeset, fn field, changeset ->
      normalize_field(changeset, field, opts[:allow_nil_fields] || [])
    end)
  end

  defp normalize_field(changeset, field, allow_nil_fields) do
    value = Changeset.get_attribute(changeset, field)

    cond do
      not Changeset.changing_attribute?(changeset, field) ->
        changeset

      is_nil(value) and field in allow_nil_fields ->
        changeset

      true ->
        normalize_value(changeset, field, value)
    end
  end

  defp normalize_value(changeset, field, value) do
    case Currency.normalize_code(value) do
      {:ok, code} -> Changeset.force_change_attribute(changeset, field, code)
      {:error, error} -> Changeset.add_error(changeset, field: field, message: error.message)
    end
  end
end
