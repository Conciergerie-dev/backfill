# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Policies do
  @moduledoc """
  Context module for managing accounting policies.

  Provides functions to create, read, update, and delete accounting policies.
  Also includes static policy templates that can be cloned by tenants.
  """

  import Ecto.Query
  alias Backfill.Actor
  alias Backfill.Permissions
  alias Backfill.Policies.{AccountingPolicy, RuleMatcher, Templates}
  alias Backfill.Repo
  alias Backfill.Repo.MigrationScope
  alias Backfill.TenantContext
  alias Backfill.UserManagement

  @doc """
  Lists all policies for a given tenant, including available templates.

  ## Examples

      iex> list_policies(tenant_id)
      [%AccountingPolicy{}, ...]

  """
  def list_policies(tenant_id) do
    TenantContext.with(tenant_id, fn ->
      AccountingPolicy
      |> where([p], p.tenant_id == ^tenant_id or (is_nil(p.tenant_id) and p.is_template == true))
      |> order_by([p], desc: p.is_template, desc: p.inserted_at)
      |> Repo.all()
    end)
  end

  @doc """
  Lists policies filtered by category.

  ## Examples

      iex> list_policies_by_category(tenant_id, "saas")
      [%AccountingPolicy{}, ...]

  """
  def list_policies_by_category(tenant_id, category) do
    TenantContext.with(tenant_id, fn ->
      AccountingPolicy
      |> where(
        [p],
        (p.tenant_id == ^tenant_id or (is_nil(p.tenant_id) and p.is_template == true)) and
          p.category == ^category
      )
      |> order_by([p], desc: p.is_template, desc: p.inserted_at)
      |> Repo.all()
    end)
  end

  @doc """
  Lists only template policies (platform-provided).

  ## Examples

      iex> list_templates()
      [%AccountingPolicy{}, ...]

  """
  def list_templates do
    TenantContext.with(nil, fn ->
      AccountingPolicy
      |> where([p], is_nil(p.tenant_id) and p.is_template == true)
      |> order_by([p], [:category, :name])
      |> Repo.all()
    end)
  end

  @doc """
  Lists template policies filtered by category.
  """
  def list_templates_by_category(category) do
    TenantContext.with(nil, fn ->
      AccountingPolicy
      |> where([p], is_nil(p.tenant_id) and p.is_template == true and p.category == ^category)
      |> order_by([p], [:name])
      |> Repo.all()
    end)
  end

  @doc """
  Lists only custom policies for a tenant.

  ## Examples

      iex> list_custom_policies(tenant_id)
      [%AccountingPolicy{}, ...]

  """
  def list_custom_policies(tenant_id) do
    TenantContext.with(tenant_id, fn ->
      AccountingPolicy
      |> where([p], p.tenant_id == ^tenant_id and p.is_template == false)
      |> order_by([p], desc: p.inserted_at)
      |> Repo.all()
    end)
  end

  @doc """
  Gets a single policy.

  Raises `Ecto.NoResultsError` if the policy does not exist.

  ## Examples

      iex> get_policy!(tenant_id, id)
      %AccountingPolicy{}

      iex> get_policy!(tenant_id, "invalid")
      ** (Ecto.NoResultsError)

  """
  def get_policy!(tenant_id, id) do
    TenantContext.with(tenant_id, fn ->
      AccountingPolicy
      |> where(
        [p],
        (p.tenant_id == ^tenant_id or (is_nil(p.tenant_id) and p.is_template == true)) and
          p.id == ^id
      )
      |> Repo.one!()
    end)
  end

  @doc """
  Gets a single policy, returns nil if not found.

  ## Examples

      iex> get_policy(tenant_id, id)
      %AccountingPolicy{}

      iex> get_policy(tenant_id, "invalid")
      nil

  """
  def get_policy(tenant_id, id) do
    TenantContext.with(tenant_id, fn ->
      AccountingPolicy
      |> where(
        [p],
        (p.tenant_id == ^tenant_id or (is_nil(p.tenant_id) and p.is_template == true)) and
          p.id == ^id
      )
      |> Repo.one()
    end)
  end

  @doc """
  Gets a policy template by its template_key.

  ## Examples

      iex> get_template("saas_revenue_recognition")
      %AccountingPolicy{}

  """
  def get_template(template_key) do
    TenantContext.with(nil, fn ->
      AccountingPolicy
      |> where(
        [p],
        is_nil(p.tenant_id) and p.template_key == ^template_key and p.is_template == true
      )
      |> Repo.one()
    end)
  end

  @doc """
  Syncs static template definitions using the privileged database maintenance role.

  This seed-only path requires table ownership. Tenant-facing mutations must use
  the actor-authorized custom-policy functions below.
  """
  def sync_templates! do
    MigrationScope.with_owner_access(Repo, ["accounting_policies"], fn ->
      Enum.each(Templates.list_templates(), &upsert_template/1)
    end)

    :ok
  end

  defp upsert_template(template) do
    attrs = %{
      tenant_id: nil,
      name: template.name,
      description: template.description,
      policy_type: "template",
      category: template.category,
      status: template.status || "active",
      policy_code: Map.get(template, :policy_code),
      policy_config: Map.get(template, :policy_config) || %{},
      is_template: true,
      template_key: template.template_key
    }

    existing =
      AccountingPolicy
      |> where(
        [p],
        is_nil(p.tenant_id) and p.is_template == true and p.template_key == ^template.template_key
      )
      |> Repo.one()

    case existing do
      nil ->
        %AccountingPolicy{}
        |> AccountingPolicy.changeset(attrs)
        |> Repo.insert!()

      existing ->
        existing
        |> AccountingPolicy.changeset(attrs)
        |> Repo.update!()
    end
  end

  @doc """
  Creates a new policy.

  ## Examples

      iex> create_policy(%{field: value})
      {:ok, %AccountingPolicy{}}

      iex> create_policy(%{field: bad_value})
      {:error, %Ecto.Changeset{}}

  """
  def create_policy(attrs \\ %{}, opts \\ []) do
    tenant_id = Map.get(attrs, :tenant_id) || Map.get(attrs, "tenant_id")

    with :ok <- authorize_mutation(tenant_id, opts) do
      Repo.with_tenant(tenant_id, fn ->
        %AccountingPolicy{}
        |> AccountingPolicy.tenant_changeset(attrs)
        |> Repo.insert()
      end)
    end
  end

  @doc """
  Updates a policy.

  ## Examples

      iex> update_policy(policy, %{field: new_value})
      {:ok, %AccountingPolicy{}}

      iex> update_policy(policy, %{field: bad_value})
      {:error, %Ecto.Changeset{}}

  """
  def update_policy(policy, attrs, opts \\ [])

  def update_policy(%AccountingPolicy{is_template: false} = policy, attrs, opts) do
    with :ok <- authorize_mutation(policy.tenant_id, opts) do
      Repo.with_tenant(policy.tenant_id, fn ->
        policy
        |> AccountingPolicy.tenant_changeset(attrs)
        |> Repo.update()
      end)
    end
  end

  def update_policy(%AccountingPolicy{}, _attrs, _opts), do: {:error, :forbidden}

  @doc """
  Deletes a policy.

  ## Examples

      iex> delete_policy(policy)
      {:ok, %AccountingPolicy{}}

      iex> delete_policy(policy)
      {:error, %Ecto.Changeset{}}

  """
  def delete_policy(policy, opts \\ [])

  def delete_policy(%AccountingPolicy{is_template: false} = policy, opts) do
    with :ok <- authorize_mutation(policy.tenant_id, opts) do
      Repo.with_tenant(policy.tenant_id, fn -> Repo.delete(policy) end)
    end
  end

  def delete_policy(%AccountingPolicy{}, _opts), do: {:error, :forbidden}

  @doc """
  Returns an `%Ecto.Changeset{}` for tracking policy changes.

  ## Examples

      iex> change_policy(policy)
      %Ecto.Changeset{data: %AccountingPolicy{}}

  """
  def change_policy(%AccountingPolicy{} = policy, attrs \\ %{}) do
    AccountingPolicy.changeset(policy, attrs)
  end

  @doc """
  Clones a template policy for a specific tenant.

  ## Examples

      iex> clone_template(template_id, tenant_id, custom_name)
      {:ok, %AccountingPolicy{}}

  """
  def clone_template(template_id, tenant_id, custom_name \\ nil, opts \\ []) do
    with :ok <- authorize_mutation(tenant_id, opts),
         %AccountingPolicy{tenant_id: nil, is_template: true} = template <-
           get_policy(tenant_id, template_id) do
      attrs = %{
        tenant_id: tenant_id,
        name: custom_name || "#{template.name} (Custom)",
        description: template.description,
        policy_type: "custom",
        category: template.category,
        status: "draft",
        policy_code: template.policy_code,
        policy_config: template.policy_config,
        is_template: false,
        template_key: nil
      }

      create_policy(attrs, opts)
    else
      {:error, :forbidden} = error -> error
      _ -> {:error, :not_a_template}
    end
  end

  @doc """
  Updates the test status of a policy.

  ## Examples

      iex> update_test_status(policy, "success", nil)
      {:ok, %AccountingPolicy{}}

  """
  def update_test_status(%AccountingPolicy{} = policy, status, error \\ nil, opts \\ []) do
    attrs = %{
      last_test_at: DateTime.utc_now(),
      last_test_status: status,
      last_test_error: error
    }

    update_policy(policy, attrs, opts)
  end

  @doc """
  Counts policies by category for a tenant.

  ## Examples

      iex> count_by_category(tenant_id)
      %{saas: 3, ecommerce: 2, fintech: 1}

  """
  def count_by_category(tenant_id) do
    TenantContext.with(tenant_id, fn ->
      AccountingPolicy
      |> where([p], p.tenant_id == ^tenant_id)
      |> group_by([p], p.category)
      |> select([p], {p.category, count(p.id)})
      |> Repo.all()
      |> Map.new()
    end)
  end

  @doc """
  Counts policies by status for a tenant.

  ## Examples

      iex> count_by_status(tenant_id)
      %{draft: 2, active: 5, archived: 1}

  """
  def count_by_status(tenant_id) do
    TenantContext.with(tenant_id, fn ->
      AccountingPolicy
      |> where([p], p.tenant_id == ^tenant_id)
      |> group_by([p], p.status)
      |> select([p], {p.status, count(p.id)})
      |> Repo.all()
      |> Map.new()
    end)
  end

  @doc """
  Finds the first matching posting rule for a document type and payload.

  Queries active AccountingPolicy records for the tenant, ordered by priority,
  and returns the first rule whose conditions match the payload.

  ## Parameters
  - `tenant_id` - The tenant UUID
  - `document_type` - The document type (e.g., "expense", "invoice")
  - `payload` - The document payload map to match against

  ## Returns
  - `%AccountingPolicy{}` if a matching rule is found
  - `nil` if no rules match

  ## Examples

      iex> get_matching_rule(tenant_id, "expense", %{"category" => "Software"})
      %AccountingPolicy{policy_config: %{"target_account_code" => "5200", ...}}

      iex> get_matching_rule(tenant_id, "expense", %{"category" => "Unknown"})
      nil

  """
  def get_matching_rule(tenant_id, document_type, payload) do
    TenantContext.with(tenant_id, fn ->
      AccountingPolicy
      |> where([p], p.tenant_id == ^tenant_id)
      |> where([p], p.status == "active")
      |> where([p], p.policy_type == "custom")
      |> filter_by_document_type(document_type)
      |> order_by([p], asc: p.priority, asc: p.inserted_at)
      |> Repo.all()
      |> Enum.find(fn policy ->
        RuleMatcher.match?(policy.policy_config, payload)
      end)
    end)
  end

  @doc """
  Finds the first matching rule in an already-resolved manifest snapshot.

  This is the query-free counterpart to `get_matching_rule/3`. It is used by
  policy execution after the execution-manifest boundary so a rule cannot
  change between capture and posting (or between planning and certification).
  """
  @spec get_matching_rule_from_snapshot([map()], String.t(), map()) :: map() | nil
  def get_matching_rule_from_snapshot(rules, document_type, payload)
      when is_list(rules) and is_binary(document_type) and is_map(payload) do
    rules
    |> Enum.filter(&snapshot_rule_candidate?(&1, document_type))
    |> Enum.sort_by(&snapshot_rule_sort_key/1)
    |> Enum.find(&snapshot_rule_matches?(&1, payload))
  end

  def get_matching_rule_from_snapshot(_rules, _document_type, _payload), do: nil

  @doc """
  Lists active posting rules for a tenant, optionally filtered by rule type.

  ## Parameters
  - `tenant_id` - The tenant UUID
  - `opts` - Optional keyword list:
    - `:rule_type` - Filter by rule type (e.g., "category_match", "vendor_match")

  ## Examples

      iex> list_posting_rules(tenant_id)
      [%AccountingPolicy{}, ...]

      iex> list_posting_rules(tenant_id, rule_type: "category_match")
      [%AccountingPolicy{policy_config: %{"rule_type" => "category_match", ...}}, ...]

  """
  def list_posting_rules(tenant_id, opts \\ []) do
    rule_type = Keyword.get(opts, :rule_type)
    active_only = Keyword.get(opts, :active_only, false)

    TenantContext.with(tenant_id, fn ->
      query =
        AccountingPolicy
        |> where([p], p.tenant_id == ^tenant_id)
        |> where([p], p.policy_type == "custom")
        |> order_by([p], asc: p.priority, asc: p.name)

      query =
        if active_only do
          where(query, [p], p.status == "active")
        else
          # Include active and draft rules for UI display, exclude archived
          where(query, [p], p.status in ["active", "draft"])
        end

      query =
        if rule_type do
          where(query, [p], fragment("?->>'rule_type' = ?", p.policy_config, ^rule_type))
        else
          query
        end

      Repo.all(query)
    end)
  end

  defp snapshot_rule_applies?(config, document_type) do
    case Map.get(config, "applicable_document_types") do
      nil ->
        true

      types when is_list(types) ->
        Enum.any?(types, &(is_binary(&1) and String.contains?(&1, document_type)))

      types when is_binary(types) ->
        String.contains?(types, document_type)

      _other ->
        false
    end
  end

  defp snapshot_rule_candidate?(rule, document_type) do
    snapshot_rule_value(rule, :status) == "active" and
      snapshot_rule_value(rule, :policy_type) == "custom" and
      snapshot_rule_applies?(snapshot_rule_value(rule, :policy_config, %{}), document_type)
  end

  defp snapshot_rule_sort_key(rule) do
    {
      snapshot_rule_value(rule, :priority, 100),
      snapshot_rule_value(rule, :inserted_at),
      rule |> snapshot_rule_value(:id, "") |> to_string()
    }
  end

  defp snapshot_rule_matches?(rule, payload) do
    rule
    |> snapshot_rule_value(:policy_config, %{})
    |> RuleMatcher.match?(payload)
  end

  defp snapshot_rule_value(rule, key, default \\ nil) do
    Map.get(rule, key) || Map.get(rule, Atom.to_string(key)) || default
  end

  # Private helpers

  defp authorize_mutation(tenant_id, opts) when is_binary(tenant_id) do
    case Keyword.get(opts, :actor) do
      %Actor{user: %{id: _user_id}, tenant: %{id: ^tenant_id}} = actor ->
        UserManagement.authorize_tenant_admin(tenant_id, actor)

      %Actor{user: nil, tenant: %{id: ^tenant_id}} = actor ->
        if Permissions.has_permission?(actor, "admin:write"), do: :ok, else: {:error, :forbidden}

      _ ->
        {:error, :forbidden}
    end
  end

  defp authorize_mutation(_tenant_id, _opts), do: {:error, :forbidden}

  defp filter_by_document_type(query, document_type) do
    # Match rules that apply to the given document type
    # Rules can specify applicable_document_types in policy_config, or apply to all if not specified
    where(
      query,
      [p],
      fragment(
        "?->>'applicable_document_types' IS NULL OR ?->>'applicable_document_types' LIKE ?",
        p.policy_config,
        p.policy_config,
        ^"%#{document_type}%"
      )
    )
  end
end
