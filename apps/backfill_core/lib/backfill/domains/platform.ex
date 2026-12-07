# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Domains.Platform do
  @moduledoc """
  Domain for tenant and platform configuration resources.

  Includes tenant management, connections, secrets, destinations, and credentials.
  """
  use Ash.Domain, otp_app: :backfill_core

  authorization do
    authorize(:when_requested)
  end

  resources do
    resource Backfill.Resources.Tenant do
      define(:create_tenant, action: :create)
      define(:update_tenant, action: :update)
      define(:update_tenant_admin_settings, action: :update_admin_settings)
      define(:update_tenant_functional_currency, action: :update_functional_currency)

      define(:transition_tenant_currency_capability,
        action: :transition_currency_capability,
        args: [:currency_capability]
      )

      define(:get_tenant, action: :read, get_by: [:id])
      define(:get_tenant_by_slug, action: :read, get_by: [:slug])
      define(:list_tenants, action: :read)
      define(:destroy_tenant, action: :destroy)
      define(:set_tenant_closing_date, action: :set_closing_date)
      define(:set_tenant_closing_date_password, action: :set_closing_date_password)
      define(:clear_tenant_closing_date_password, action: :clear_closing_date_password)
    end

    resource Backfill.Resources.TenantConnection do
      define(:create_connection, action: :create)
      define(:update_connection, action: :update)
      define(:get_connection, action: :read, get_by: [:id])
      define(:list_connections, action: :read)
      define(:destroy_connection, action: :destroy)
    end

    resource Backfill.Resources.TenantSecret do
      define(:create_secret, action: :create)
      define(:update_secret, action: :update)
      define(:get_secret, action: :read, get_by: [:id])
      define(:list_secrets, action: :read)
      define(:destroy_secret, action: :destroy)
    end

    resource Backfill.Resources.TenantDestination do
      define(:create_destination, action: :create)
      define(:update_destination, action: :update)
      define(:list_enabled_destinations, action: :list_enabled)
      define(:list_all_destinations, action: :read)
    end

    resource Backfill.Resources.ConnectorExtension do
      define(:get_connector_extension, action: :read, get_by: [:id])
      define(:list_connector_extensions, action: :read)
    end

    resource Backfill.Resources.ConnectorConnection do
      define(:get_connector_connection, action: :read, get_by: [:id])

      define(:get_connector_connection_by_key,
        action: :by_connector_connection,
        args: [:connector_key, :connection_id],
        get?: true
      )

      define(:list_connector_connections, action: :read)
    end

    resource Backfill.Resources.CurrencyOperationalEvent do
      define(:record_currency_operational_event, action: :record)
      define(:list_currency_operational_events, action: :read)
    end

    resource Backfill.Resources.Extension do
      define(:list_extensions, action: :read)
    end

    resource Backfill.Resources.SavedView do
      define(:create_saved_view, action: :create)
      define(:update_saved_view, action: :update)
      define(:get_saved_view, action: :read, get_by: [:id])
      define(:list_saved_views, action: :read)
      define(:list_saved_views_for_scope, action: :for_scope, args: [:scope])
      define(:list_default_views_for_scope, action: :defaults_for_scope, args: [:scope])
      define(:destroy_saved_view, action: :destroy)
    end

    resource Backfill.Resources.TenantUser do
      define(:create_tenant_user, action: :create)
      define(:update_tenant_user, action: :update)
      define(:get_tenant_user, action: :read, get_by: [:id])

      define(:get_tenant_user_for_user_and_tenant,
        action: :by_user_and_tenant,
        args: [:user_id, :tenant_id],
        get?: true
      )

      define(:list_tenant_users_for_user, action: :for_user, args: [:user_id])
      define(:list_tenant_users, action: :read)
      define(:destroy_tenant_user, action: :destroy)
    end

    resource Backfill.Resources.TenantFeature do
      define(:create_tenant_feature, action: :create)
      define(:update_tenant_feature, action: :update)
      define(:list_tenant_features, action: :read)
      define(:destroy_tenant_feature, action: :destroy)
    end

    resource Backfill.Resources.AuditLog do
      define(:create_audit_log, action: :create)
      define(:list_audit_logs, action: :list_for_tenant)

      define(:list_audit_logs_for_resource,
        action: :list_for_resource,
        args: [:resource_type, :resource_id]
      )
    end

    resource Backfill.Resources.ExtensionVersion do
      define(:list_extension_versions, action: :read)
      define(:list_versions_for_extension, action: :for_extension, args: [:extension_id])
    end

    resource Backfill.Resources.ExtensionData do
      define(:create_extension_data, action: :create)
      define(:update_extension_data, action: :update)
      define(:get_extension_data, action: :read, get_by: [:id])

      define(:get_extension_data_for_resource,
        action: :for_resource,
        args: [:extension_key, :resource_type, :resource_id]
      )

      define(:list_extension_data_for_extension,
        action: :for_extension,
        args: [:extension_key, :resource_type]
      )

      define(:list_extension_data_by_status,
        action: :by_status,
        args: [:extension_key, :resource_type, :status]
      )

      define(:find_extension_data_by_field,
        action: :by_field,
        args: [:extension_key, :resource_type, :field_name, :field_value],
        get?: true
      )

      define(:list_extension_data_by_field,
        action: :by_field,
        args: [:extension_key, :resource_type, :field_name, :field_value]
      )

      define(:destroy_extension_data, action: :destroy)
    end
  end
end
