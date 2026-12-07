# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.Changes.ResolveCountryCode do
  @moduledoc """
  Ash change that fills `country_code` from `country` via
  `Backfill.Addresses.CountryCode.resolve/1` when `country` is present and
  `country_code` is blank.

  Replaces the legacy `upcase(left(country, 2))` default that produced
  invalid codes for long-form country names (e.g. "United States" → "UN").

  Non-destructive: if the caller supplied a `country_code` explicitly it is
  preserved. If the country is unknown, the field stays nil so downstream
  writers can decide how to handle missing ISO codes rather than shipping
  garbage.
  """
  use Ash.Resource.Change

  alias Backfill.Addresses.CountryCode

  @impl true
  def change(changeset, _opts, _context) do
    Ash.Changeset.before_action(changeset, fn changeset ->
      country = Ash.Changeset.get_attribute(changeset, :country)
      existing = Ash.Changeset.get_attribute(changeset, :country_code)

      cond do
        is_nil(country) or country == "" ->
          changeset

        is_binary(existing) and existing != "" ->
          changeset

        true ->
          case CountryCode.resolve(country) do
            nil -> changeset
            code -> Ash.Changeset.force_change_attribute(changeset, :country_code, code)
          end
      end
    end)
  end
end
