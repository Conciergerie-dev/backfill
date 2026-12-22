# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Tenants do
  @moduledoc """
  Context for managing tenants (organizations) powered by Ash resources.
  """

  import Ecto.Query, only: [from: 2]
  require Ash.Query
  alias Ash.{Changeset, Query}
  alias Backfill.Domains.Platform
  alias Backfill.Privacy.Deletion
  alias Backfill.Repo
  alias Backfill.Resources.Tenant

  @admin_setting_keys MapSet.new([
                        :assistant_enabled,
                        :posting_mode,
                        :approval_settings,
                        :nav_visibility,
                        :dashboard_config,
                        :timezone,
                        :digest_settings,
                        :vat_settings,
                        :automation_settings
                      ])

  @doc """
  Returns all tenants ordered alphabetically. Accepts optional `:search` term.
  """
  def list_tenants(opts \\ []) do
    search = Keyword.get(opts, :search)

    query =
      Tenant
      |> Query.for_read(:read)
      |> Query.sort(name: :asc)
      |> maybe_search(search)

    Repo.with_cross_tenant_lookup(fn ->
      Platform.list_tenants!(query: query)
    end)
  end

  @doc "Lists company IDs for instance tasks that then process each company in its own scope."
  def list_ids do
    Repo.with_cross_tenant_lookup(fn ->
      Repo.all(from(t in Tenant, order_by: t.id, select: t.id))
    end)
  end

  def get_tenant!(id), do: Platform.get_tenant!(id, tenant: id)

  @doc """
  Fetches a tenant by ID. Returns {:ok, tenant} or {:error, :not_found}.
  """
  def get_tenant(id) when is_binary(id) do
    case Ash.get(Tenant, id, tenant: id) do
      {:ok, tenant} -> {:ok, tenant}
      {:error, _} -> {:error, :not_found}
    end
  end

  def get_tenant(_), do: {:error, :not_found}

  @doc """
  Fetches a tenant by slug. Raises if not found.
  """
  def get_tenant_by_slug!(slug) when is_binary(slug) do
    Repo.with_cross_tenant_lookup(fn ->
      Tenant
      |> Query.for_read(:read)
      |> Query.filter(slug == ^slug)
      |> Ash.read_one!()
      |> case do
        nil -> raise Ash.Error.Query.NotFound, resource: Tenant
        tenant -> tenant
      end
    end)
  end

  @doc """
  Fetches a tenant by ID without an existing tenant context.

  This is for explicit pre-authentication or system-admin reads. Regular
  tenant-scoped code should prefer `get_tenant/1`.
  """
  def get_tenant_cross_tenant!(id) when is_binary(id) do
    Repo.with_cross_tenant_lookup(fn ->
      Platform.get_tenant!(id)
    end)
  end

  @doc """
  Creates a tenant with slug auto-generated when omitted.

  Options:
    - `:return_notifications?` - When true, returns notifications instead of sending them.
      Useful when creating inside an Ecto transaction.
  """
  def create_tenant(attrs, opts \\ []) do
    attrs =
      attrs
      |> Enum.into(%{})
      |> maybe_put_slug()
      |> normalize_attrs()
      |> Map.put_new(:id, Ecto.UUID.generate())

    ash_opts =
      []
      |> Keyword.put(:tenant, attrs.id)
      |> Keyword.put(:actor, opts[:actor])
      |> maybe_put_return_notifications(opts[:return_notifications?])
      |> Enum.reject(fn {_key, value} -> is_nil(value) end)

    case Platform.create_tenant(attrs, ash_opts) do
      {:ok, tenant, notifications} when is_list(notifications) ->
        {:ok, tenant, notifications}

      {:ok, tenant} ->
        {:ok, tenant}

      error ->
        error
    end
  end

  def update_tenant(%Tenant{} = tenant, attrs, opts \\ []) do
    attrs =
      attrs
      |> Enum.into(%{})
      |> maybe_put_slug()
      |> normalize_attrs()

    opts =
      Enum.reject(opts, fn
        {_key, nil} -> true
        _ -> false
      end)

    opts = Keyword.put(opts, :tenant, tenant.id)

    {admin_attrs, regular_attrs} = Map.split(attrs, MapSet.to_list(@admin_setting_keys))

    case {regular_attrs, admin_attrs} do
      {regular_attrs, admin_attrs}
      when map_size(regular_attrs) > 0 and map_size(admin_attrs) > 0 ->
        update_tenant_in_steps(tenant, regular_attrs, admin_attrs, opts)

      {regular_attrs, _admin_attrs} when map_size(regular_attrs) > 0 ->
        Platform.update_tenant(tenant, regular_attrs, opts)

      {_regular_attrs, admin_attrs} when map_size(admin_attrs) > 0 ->
        Platform.update_tenant_admin_settings(tenant, admin_attrs, opts)

      _ ->
        Platform.update_tenant(tenant, attrs, opts)
    end
    |> case do
      {:ok, %{assistant_enabled: false} = updated} = result ->
        Phoenix.PubSub.broadcast(
          Backfill.PubSub,
          "assistant:tenant:#{updated.id}",
          {:assistant_disabled, updated.id}
        )

        result

      result ->
        result
    end
  end

  defp update_tenant_in_steps(tenant, regular_attrs, admin_attrs, opts) do
    Repo.transaction(fn ->
      Repo.put_tenant(tenant.id)

      result =
        with {:ok, updated} <- Platform.update_tenant(tenant, regular_attrs, opts) do
          Platform.update_tenant_admin_settings(updated, admin_attrs, opts)
        end

      case result do
        {:ok, updated} -> updated
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
  end

  def set_closing_date(%Tenant{} = tenant, attrs, opts \\ []) do
    attrs =
      attrs
      |> Enum.into(%{})
      |> normalize_attrs()
      |> Map.take([:books_closed_through, :closing_date_enforcement])

    opts =
      [tenant: tenant.id, actor: opts[:actor]]
      |> Enum.reject(fn {_key, value} -> is_nil(value) end)

    case Platform.set_tenant_closing_date(tenant, attrs, opts) do
      {:ok, updated_tenant} ->
        log_closing_date_update(tenant, updated_tenant, opts[:actor])
        {:ok, updated_tenant}

      error ->
        error
    end
  end

  def set_closing_date_password(%Tenant{} = tenant, password, opts \\ []) do
    opts =
      [tenant: tenant.id, actor: opts[:actor]]
      |> Enum.reject(fn {_key, value} -> is_nil(value) end)

    case Platform.set_tenant_closing_date_password(tenant, %{password: password}, opts) do
      {:ok, updated_tenant} ->
        Backfill.Audit.log(tenant.id, %{
          actor_type: actor_type(opts[:actor]),
          actor_id: Backfill.Actor.user_id(opts[:actor]),
          actor_label: actor_label(opts[:actor]),
          action: "closing_date.password_updated",
          resource_type: "tenant",
          resource_id: tenant.id,
          summary: "Updated closing-date password",
          metadata: %{"password_changed" => true},
          ip_address: actor_ip(opts[:actor])
        })

        {:ok, updated_tenant}

      error ->
        error
    end
  end

  def clear_closing_date_password(%Tenant{} = tenant, opts \\ []) do
    opts =
      [tenant: tenant.id, actor: opts[:actor]]
      |> Enum.reject(fn {_key, value} -> is_nil(value) end)

    case Platform.clear_tenant_closing_date_password(tenant, %{}, opts) do
      {:ok, updated_tenant} ->
        Backfill.Audit.log(tenant.id, %{
          actor_type: actor_type(opts[:actor]),
          actor_id: Backfill.Actor.user_id(opts[:actor]),
          actor_label: actor_label(opts[:actor]),
          action: "closing_date.password_cleared",
          resource_type: "tenant",
          resource_id: tenant.id,
          summary: "Cleared closing-date password",
          metadata: %{"password_cleared" => true},
          ip_address: actor_ip(opts[:actor])
        })

        {:ok, updated_tenant}

      error ->
        error
    end
  end

  def delete_tenant(%Tenant{} = tenant) do
    Deletion.delete_tenant(tenant)
  end

  @doc """
  Returns an Ash changeset for tenant forms.
  """
  def change_tenant(tenant, attrs \\ %{})

  def change_tenant(%Tenant{id: nil}, attrs) do
    attrs =
      attrs
      |> Enum.into(%{})
      |> normalize_attrs()

    Changeset.for_create(Tenant, :create, attrs)
  end

  def change_tenant(%Tenant{} = tenant, attrs) do
    attrs =
      attrs
      |> Enum.into(%{})
      |> normalize_attrs()

    Changeset.for_update(tenant, :update, attrs)
  end

  defp maybe_search(query, term) when term in [nil, ""], do: query

  defp maybe_search(query, term) do
    like = "%#{String.downcase(term)}%"
    Query.filter(query, ilike(name, ^like) or ilike(slug, ^like))
  end

  defp maybe_put_return_notifications(opts, true),
    do: Keyword.put(opts, :return_notifications?, true)

  defp maybe_put_return_notifications(opts, _), do: opts

  defp log_closing_date_update(old_tenant, updated_tenant, actor) do
    changes =
      %{
        books_closed_through: updated_tenant.books_closed_through,
        closing_date_enforcement: updated_tenant.closing_date_enforcement
      }
      |> Enum.reduce(%{}, fn {key, new_value}, acc ->
        old_value = Map.get(old_tenant, key)

        if old_value == new_value do
          acc
        else
          Map.put(acc, key, %{from: audit_value(old_value), to: audit_value(new_value)})
        end
      end)

    if map_size(changes) > 0 do
      Backfill.Audit.log(old_tenant.id, %{
        actor_type: actor_type(actor),
        actor_id: Backfill.Actor.user_id(actor),
        actor_label: actor_label(actor),
        action: "closing_date.updated",
        resource_type: "tenant",
        resource_id: old_tenant.id,
        summary: "Updated period close settings",
        metadata: %{"changes" => changes},
        ip_address: actor_ip(actor)
      })
    end
  end

  defp audit_value(nil), do: nil
  defp audit_value(%Date{} = date), do: Date.to_iso8601(date)
  defp audit_value(value) when is_atom(value), do: Atom.to_string(value)
  defp audit_value(value), do: value

  defp actor_type(%Backfill.Actor{api_client_id: id}) when is_binary(id), do: "api_client"
  defp actor_type(%Backfill.Actor{user: %{}}), do: "user"
  defp actor_type(_), do: "system"

  defp actor_label(%Backfill.Actor{api_client_name: name}) when is_binary(name), do: name
  defp actor_label(%Backfill.Actor{user: %{name: name}}) when is_binary(name), do: name
  defp actor_label(%Backfill.Actor{user: %{email: email}}) when is_binary(email), do: email
  defp actor_label(%Backfill.Actor{is_system_admin: true}), do: "System"
  defp actor_label(_), do: nil

  defp actor_ip(%Backfill.Actor{ip_address: ip}) when is_binary(ip), do: ip
  defp actor_ip(_), do: nil

  defp maybe_put_slug(%{"slug" => slug} = attrs) when is_binary(slug) and slug != "", do: attrs
  defp maybe_put_slug(%{slug: slug} = attrs) when is_binary(slug) and slug != "", do: attrs

  defp maybe_put_slug(attrs) do
    # Only auto-generate slug if name is being set
    name = Map.get(attrs, "name") || Map.get(attrs, :name)

    if name && name != "" do
      base_slug = slugify(name)
      unique_slug = ensure_unique_slug(base_slug)
      Map.put(attrs, "slug", unique_slug)
    else
      # Don't add slug if no name is provided (for partial updates)
      attrs
    end
  end

  defp ensure_unique_slug(base_slug) do
    if slug_exists?(base_slug) do
      # Add a short random suffix
      suffix = :crypto.strong_rand_bytes(4) |> Base.encode16(case: :lower)
      "#{base_slug}-#{suffix}"
    else
      base_slug
    end
  end

  defp slug_exists?(slug) do
    Repo.with_cross_tenant_lookup(fn ->
      Tenant
      |> Query.for_read(:read)
      |> Query.filter(slug == ^slug)
      |> Ash.read!()
      |> Enum.any?()
    end)
  end

  def slugify(name) when is_binary(name) do
    name
    |> String.downcase()
    |> String.replace(~r/[^a-z0-9\s-]/u, "")
    |> String.replace(~r/\s+/u, "-")
    |> String.replace(~r/-+/u, "-")
    |> String.trim("-")
  end

  @doc """
  Generates a unique slug by appending a short random suffix.
  Example: "acme-corp" -> "acme-corp-x7k2m"
  """
  def unique_slugify(name) when is_binary(name) do
    base = slugify(name)
    suffix = :crypto.strong_rand_bytes(4) |> Base.encode32(case: :lower, padding: false)
    "#{base}-#{suffix}"
  end

  defp normalize_attrs(%Tenant{} = attrs), do: attrs

  defp normalize_attrs(attrs) do
    attrs
    |> Enum.into(%{})
    |> Enum.reduce(%{}, fn {key, value}, acc ->
      case normalize_key(key) do
        nil -> acc
        normalized -> Map.put(acc, normalized, value)
      end
    end)
  end

  defp normalize_key(key) when is_atom(key), do: key
  defp normalize_key("id"), do: :id
  defp normalize_key("name"), do: :name
  defp normalize_key("slug"), do: :slug
  defp normalize_key("stytch_organization_id"), do: :stytch_organization_id
  defp normalize_key("fiscal_year_start_month"), do: :fiscal_year_start_month
  defp normalize_key("books_closed_through"), do: :books_closed_through
  defp normalize_key("closing_date_enforcement"), do: :closing_date_enforcement
  defp normalize_key("posting_mode"), do: :posting_mode
  defp normalize_key("approval_settings"), do: :approval_settings
  defp normalize_key("nav_visibility"), do: :nav_visibility
  defp normalize_key("dashboard_config"), do: :dashboard_config
  defp normalize_key("timezone"), do: :timezone
  defp normalize_key("digest_settings"), do: :digest_settings
  defp normalize_key("vat_settings"), do: :vat_settings
  defp normalize_key("automation_settings"), do: :automation_settings
  defp normalize_key("onboarding_step"), do: :onboarding_step
  defp normalize_key("onboarding_completed_at"), do: :onboarding_completed_at
  defp normalize_key("industry"), do: :industry
  defp normalize_key("business_type"), do: :business_type
  defp normalize_key("country"), do: :country
  defp normalize_key("functional_currency"), do: :functional_currency
  defp normalize_key("coa_template"), do: :coa_template
  defp normalize_key("bank_connection_skipped"), do: :bank_connection_skipped
  defp normalize_key("opening_balances_skipped"), do: :opening_balances_skipped
  # Contact info
  defp normalize_key("email"), do: :email
  defp normalize_key("phone"), do: :phone
  defp normalize_key("website"), do: :website
  defp normalize_key("address"), do: :address
  # Legal info
  defp normalize_key("legal_name"), do: :legal_name
  defp normalize_key("encrypted_tax_id"), do: :encrypted_tax_id
  defp normalize_key("legal_address"), do: :legal_address
  defp normalize_key("legal_address_same_as_business"), do: :legal_address_same_as_business
  defp normalize_key("calculation_settings"), do: :calculation_settings
  defp normalize_key(_), do: nil
end
