# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.Changes.ClearAddressDefaults do
  @moduledoc """
  Ash change that clears the previous default billing/shipping address
  when a new one is being set as default for the same entity.

  Uses direct SQL to avoid recursion through Ash's change pipeline.
  """
  use Ash.Resource.Change

  import Ecto.Query

  @impl true
  def change(changeset, _opts, _context) do
    Ash.Changeset.before_action(changeset, fn changeset ->
      tenant_id = Ash.Changeset.get_attribute(changeset, :tenant_id)
      addressable_type = Ash.Changeset.get_attribute(changeset, :addressable_type)
      addressable_id = Ash.Changeset.get_attribute(changeset, :addressable_id)
      is_default_billing = Ash.Changeset.get_attribute(changeset, :is_default_billing)
      is_default_shipping = Ash.Changeset.get_attribute(changeset, :is_default_shipping)

      # Get the ID of the record being updated (nil for creates)
      current_id =
        case changeset.data do
          %{id: id} when not is_nil(id) -> id
          _ -> nil
        end

      if is_default_billing == true do
        clear_default(
          tenant_id,
          addressable_type,
          addressable_id,
          "is_default_billing",
          current_id
        )
      end

      if is_default_shipping == true do
        clear_default(
          tenant_id,
          addressable_type,
          addressable_id,
          "is_default_shipping",
          current_id
        )
      end

      changeset
    end)
  end

  defp clear_default(tenant_id, addressable_type, addressable_id, field, exclude_id) do
    query =
      from(a in "finance_addresses",
        where: a.tenant_id == type(^tenant_id, :binary_id),
        where: a.addressable_type == ^addressable_type,
        where: a.addressable_id == type(^addressable_id, :binary_id),
        where: field(a, ^String.to_existing_atom(field)) == true
      )

    query =
      if exclude_id do
        from(a in query, where: a.id != type(^exclude_id, :binary_id))
      else
        query
      end

    Backfill.Repo.update_all(query, set: [{String.to_existing_atom(field), false}])
  end
end
