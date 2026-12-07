# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Policies.AccountingPolicy do
  @moduledoc """
  Ecto schema for accounting policies.

  Stores policy metadata, configuration, priority and the last test result.

  ## Policy Types
  - `template`: Built-in, read-only policy templates provided by the platform
  - `custom`: User-created policies specific to a tenant

  ## Categories
  - `saas`: Policies for SaaS revenue recognition
  - `ecommerce`: Policies for e-commerce transactions
  - `fintech`: Policies for financial services
  - `marketplace`: Policies for marketplace platforms
  - `custom`: User-defined category

  ## Status
  - `draft`: Policy is being created/edited
  - `active`: Policy is live and processing documents
  - `archived`: Policy is no longer active but kept for historical reference
  """
  use Ecto.Schema
  import Ecto.Changeset

  @type t :: %__MODULE__{
          id: Ecto.UUID.t(),
          tenant_id: Ecto.UUID.t() | nil,
          name: String.t(),
          description: String.t() | nil,
          policy_type: String.t(),
          category: String.t() | nil,
          status: String.t(),
          policy_code: String.t() | nil,
          policy_config: map(),
          priority: integer(),
          exclusive: boolean(),
          last_test_at: DateTime.t() | nil,
          last_test_status: String.t() | nil,
          last_test_error: String.t() | nil,
          is_template: boolean(),
          template_key: String.t() | nil,
          inserted_at: DateTime.t(),
          updated_at: DateTime.t()
        }

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  schema "accounting_policies" do
    field(:tenant_id, :binary_id)
    field(:name, :string)
    field(:description, :string)
    field(:policy_type, :string)
    field(:category, :string)
    field(:status, :string, default: "draft")

    field(:policy_code, :string)
    field(:policy_config, :map, default: %{})

    # Conflict resolution fields
    field(:priority, :integer, default: 100)
    field(:exclusive, :boolean, default: false)

    field(:last_test_at, :utc_datetime)
    field(:last_test_status, :string)
    field(:last_test_error, :string)

    field(:is_template, :boolean, default: false)
    field(:template_key, :string)

    timestamps(type: :utc_datetime)
  end

  @policy_types ~w(template custom)
  @categories ~w(saas ecommerce fintech marketplace custom)
  @statuses ~w(draft active archived)

  @doc """
  Changeset for creating or updating an accounting policy.
  """
  def changeset(policy, attrs) do
    policy
    |> cast(attrs, [
      :tenant_id,
      :name,
      :description,
      :policy_type,
      :category,
      :status,
      :policy_code,
      :policy_config,
      :priority,
      :exclusive,
      :last_test_at,
      :last_test_status,
      :last_test_error,
      :is_template,
      :template_key
    ])
    |> validate_required([:name, :policy_type])
    |> validate_inclusion(:policy_type, @policy_types)
    |> validate_inclusion(:category, @categories, allow_blank: true)
    |> validate_inclusion(:status, @statuses)
    |> validate_length(:name, min: 1, max: 255)
    |> validate_number(:priority, greater_than_or_equal_to: 0)
    |> unique_constraint([:tenant_id, :name])
    |> validate_template_constraints()
  end

  defp validate_template_constraints(changeset) do
    is_template = get_field(changeset, :is_template)
    policy_type = get_field(changeset, :policy_type)

    cond do
      is_template && policy_type != "template" ->
        add_error(changeset, :is_template, "can only be true for template policy_type")

      is_template && is_nil(get_field(changeset, :template_key)) ->
        add_error(changeset, :template_key, "is required for template policies")

      true ->
        changeset
    end
  end

  @doc "Changeset for tenant-owned rules; global template identity is never writable here."
  def tenant_changeset(policy, attrs) do
    policy
    |> changeset(attrs)
    |> validate_required([:tenant_id])
    |> validate_inclusion(:policy_type, ["custom"])
    |> validate_inclusion(:is_template, [false])
    |> validate_change(:template_key, fn :template_key, _ ->
      [template_key: "is reserved for shared templates"]
    end)
    |> validate_change(:tenant_id, fn :tenant_id, tenant_id ->
      if is_nil(policy.tenant_id) or policy.tenant_id == tenant_id,
        do: [],
        else: [tenant_id: "cannot be changed"]
    end)
  end

  @doc """
  Returns valid policy types.
  """
  def policy_types, do: @policy_types

  @doc """
  Returns valid categories.
  """
  def categories, do: @categories

  @doc """
  Returns valid statuses.
  """
  def statuses, do: @statuses
end
