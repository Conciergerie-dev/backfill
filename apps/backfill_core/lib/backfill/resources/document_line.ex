# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.DocumentLine do
  @moduledoc """
  Ash resource for document line items (invoice lines, bill lines, etc.).

  Stores individual line item data for canonical documents with support for dimensions and metadata.
  """
  use Ash.Resource,
    domain: Backfill.Domains.Document,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  use Backfill.ResourceRls
  use Backfill.ResourcePolicy

  alias Ash.Changeset

  import Backfill.MapUtils, only: [maybe_put: 3]

  postgres do
    table("document_lines")
    repo(Backfill.Repo)
  end

  multitenancy do
    strategy(:attribute)
    attribute(:tenant_id)
  end

  attributes do
    uuid_primary_key(:id)
    attribute(:tenant_id, :uuid, allow_nil?: false)
    attribute(:document_id, :uuid, allow_nil?: false)
    attribute(:version_id, :uuid, allow_nil?: false)
    attribute(:line_key, :string)
    attribute(:line_number, :integer, allow_nil?: false)
    attribute(:line_type, :string, allow_nil?: false)
    attribute(:description, :string)
    attribute(:amount, :decimal, allow_nil?: false)
    attribute(:quantity, :decimal)
    attribute(:dimensions, :map, default: %{})
    timestamps(type: :utc_datetime_usec)
  end

  relationships do
    belongs_to(:tenant, Backfill.Resources.Tenant,
      attribute_type: :uuid,
      source_attribute: :tenant_id
    )

    belongs_to(:version, Backfill.Resources.CanonicalVersion,
      attribute_type: :uuid,
      source_attribute: :version_id
    )
  end

  actions do
    defaults([:read, :update, :destroy])

    create :create do
      primary?(true)

      accept([
        :tenant_id,
        :document_id,
        :version_id,
        :line_key,
        :line_number,
        :line_type,
        :description,
        :amount,
        :quantity,
        :dimensions
      ])
    end

    create :from_canonical_line do
      accept([])

      argument(:tenant_id, :uuid, allow_nil?: false)
      argument(:document_id, :uuid, allow_nil?: false)
      argument(:version_id, :uuid, allow_nil?: false)
      argument(:line, :map, allow_nil?: false)

      change(fn changeset, _ctx ->
        line =
          changeset
          |> Changeset.get_argument(:line)
          |> canonical_line()

        attrs = %{
          tenant_id: Changeset.get_argument(changeset, :tenant_id),
          document_id: Changeset.get_argument(changeset, :document_id),
          version_id: Changeset.get_argument(changeset, :version_id),
          line_key: line_key(line),
          line_number: Map.get(line, :line_number),
          line_type: Map.get(line, :line_type) || "line_item",
          description: Map.get(line, :description),
          amount: Map.get(line, :amount),
          quantity: Map.get(line, :quantity),
          dimensions: line_dimensions(line)
        }

        Enum.reduce(attrs, changeset, fn {field, value}, acc ->
          Changeset.force_change_attribute(acc, field, value)
        end)
      end)
    end
  end

  defp canonical_line(%{__struct__: _} = line), do: Map.from_struct(line)

  defp canonical_line(%{} = line) do
    Map.new(line, fn
      {key, value} when is_atom(key) -> {key, value}
      {key, value} when is_binary(key) -> {String.to_existing_atom(key), value}
    end)
  rescue
    ArgumentError -> atomize_known_keys(line)
  end

  defp canonical_line(_), do: %{}

  defp atomize_known_keys(line) do
    Enum.reduce(line, %{}, fn
      {key, value}, acc when is_atom(key) ->
        Map.put(acc, key, value)

      {key, value}, acc when is_binary(key) ->
        case safe_atom(key) do
          {:ok, atom_key} -> Map.put(acc, atom_key, value)
          :error -> acc
        end

      _, acc ->
        acc
    end)
  end

  # The normalized row stores these canonical line fields alongside user dimensions.
  @projected_fields ~w(
    product_id line_ref source_line_ref sku class_id location_id discount_amount tax_code
    tax_amount taxable_amount tax_rate tax_status tax_exempt_reason amount_includes_tax
    tax_details detail product expense_account_id expense_account_code account_id account_code
    billable customer_id unit_amount received_quantity billed_quantity
  )a
  @projected_keys ["line_key", "metadata" | Enum.map(@projected_fields, &Atom.to_string/1)]

  @doc "Extract the accounting dimensions carried by a normalized document line."
  def accounting_dimensions(dimensions) when is_map(dimensions),
    do: Map.drop(dimensions, @projected_keys)

  defp line_dimensions(line) do
    dimensions =
      case Map.get(line, :dimensions) do
        dims when is_map(dims) -> dims
        _ -> %{}
      end

    Enum.reduce(@projected_fields, dimensions, fn field, dims ->
      maybe_put(dims, Atom.to_string(field), Map.get(line, field))
    end)
    |> maybe_put("line_key", line_key(line))
    |> maybe_put("metadata", Map.get(line, :metadata) || %{})
  end

  defp safe_atom(key) do
    {:ok, String.to_existing_atom(key)}
  rescue
    ArgumentError -> :error
  end

  defp line_key(line) do
    [:line_key, :line_ref, :source_line_ref, :external_line_id]
    |> Enum.find_value(fn key ->
      case Map.get(line, key) do
        value when is_binary(value) and value != "" -> value
        _ -> nil
      end
    end)
  end
end
