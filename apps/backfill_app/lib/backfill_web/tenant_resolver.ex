# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.TenantResolver do
  @moduledoc """
  Resolves the current tenant based on configuration and environment.

  Supports two modes:
  1. **Single Tenant Mode**: Defined by `:primary_tenant_id` config.
     In this mode, the app is locked to a single tenant.
  2. **Multi-Tenant Mode**: Default. Allows switching between tenants.

  ## Pluggable Resolver

  The resolver can be configured to use a custom module for tenant resolution.
  This allows cloud/enterprise editions to implement custom resolution strategies
  (e.g., subdomain-based, JWT claims, organization slugs) without forking the core code.

  Configure a custom resolver in your runtime config:

      config :backfill_app,
        tenant_resolver_module: MyApp.CustomTenantResolver

  The custom module must implement the `BackfillWeb.TenantResolver` behaviour.
  If no custom module is configured, the default implementation is used.
  """

  alias Backfill.Accounts
  alias Backfill.Accounts.Authentication
  alias Backfill.Resources.Tenant

  @callback resolve_tenant(Plug.Conn.t() | String.t() | nil, keyword()) ::
              {:ok, Backfill.Resources.Tenant.t() | nil} | {:error, any()}

  @doc """
  Returns the configured primary tenant ID, if any.
  """
  def primary_tenant_id do
    Application.get_env(:backfill_app, :primary_tenant_id) || System.get_env("PRIMARY_TENANT_ID")
  end

  @doc """
  Checks if the application is in single-tenant mode.
  """
  def single_tenant_mode? do
    primary_tenant_id() != nil
  end

  @doc "Selects an accepted membership, requiring the configured primary tenant in single-tenant mode."
  def session_context(user, selected_id) do
    primary_id = primary_tenant_id()

    case Authentication.session_context(user, primary_id || selected_id) do
      {:ok, _user, %Tenant{id: id}, _membership} = result
      when is_nil(primary_id) or id == primary_id ->
        result

      _ ->
        :error
    end
  end

  @doc "Resolves an active impersonation target and requires any requested company to match."
  def impersonation_context(user_id, requested_id) do
    with {:ok, user_id} <- Ecto.UUID.cast(user_id),
         {:ok, _user, %{id: id}, _membership} = context <-
           session_context(Accounts.get_user(user_id), requested_id),
         true <- is_nil(requested_id) or id == requested_id do
      context
    else
      _ -> :error
    end
  end

  @doc """
  Returns the configured tenant resolver module.

  Defaults to the built-in resolver if no custom module is configured.
  """
  def resolver_module do
    Application.get_env(:backfill_app, :tenant_resolver_module, __MODULE__.Default)
  end

  @doc """
  Resolves the effective tenant for the current request context.

  Delegates to the configured resolver module, or uses the default
  implementation if no custom resolver is configured.
  """
  def resolve_tenant(conn_or_param \\ nil, opts \\ []) do
    resolver = resolver_module()

    case {primary_tenant_id(), resolver.resolve_tenant(conn_or_param, opts)} do
      {nil, result} -> result
      {id, {:ok, %Tenant{id: id}} = result} -> result
      {_id, {:error, _reason} = error} -> error
      _ -> {:error, :not_found}
    end
  end

  defmodule Default do
    @moduledoc """
    Default tenant resolver implementation.

    Resolves tenants based on:
    - Single-tenant mode: Uses configured `primary_tenant_id`
    - Multi-tenant mode: Resolves from provided ID parameter
    """

    @behaviour BackfillWeb.TenantResolver

    alias Backfill.Tenants
    alias BackfillWeb.TenantResolver

    @impl true
    def resolve_tenant(conn_or_param \\ nil, _opts \\ []) do
      case TenantResolver.primary_tenant_id() || conn_or_param do
        id when is_binary(id) -> Tenants.get_tenant(id)
        _ -> {:ok, nil}
      end
    end
  end
end
