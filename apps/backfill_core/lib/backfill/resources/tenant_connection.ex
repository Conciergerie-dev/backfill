# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.TenantConnection do
  @moduledoc """
  Ash resource for tenant connections to external systems (Stripe, QuickBooks, banks, etc.).

  Stores configuration data and references to encrypted secrets for each connector integration.

  ## Import Configuration

  The `import_config` map stores connector-specific import settings:

  - `date_field` - Field to use for incremental sync (e.g., "updated_at")
  - `default_lookback_days` - Days to look back on initial sync
  - `max_items_per_run` - Maximum items to process per import job
  - `import_start_date` - Cutover date for bank transactions (ISO8601 string, e.g., "2025-01-01")
    Only transactions on or after this date will be imported.

  ## Bank Connection Types

  For bank feeds (Chase, Amex, etc.), use connector types:
  - `stripe_financial_connections` - Stripe Financial Connections
  - `csv_bank_import` - Manual CSV upload
  """
  use Ash.Resource,
    domain: Backfill.Domains.Platform,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer],
    notifiers: [Backfill.Notifiers.AuditNotifier]

  use Backfill.ResourceRls
  use Backfill.ResourcePolicy, read: "connectors:read", write: "connectors:write"

  postgres do
    table("tenant_connections")
    repo(Backfill.Repo)
  end

  multitenancy do
    strategy(:attribute)
    attribute(:tenant_id)
    global?(true)
  end

  attributes do
    uuid_primary_key(:id)
    attribute(:tenant_id, :uuid, allow_nil?: false)
    attribute(:connector, :string, allow_nil?: false)
    attribute(:connection_id, :string, allow_nil?: false)
    attribute(:account_id, :string)
    attribute(:label, :string, allow_nil?: false)
    attribute(:secret_ref, :uuid)
    attribute(:config, :map, default: %{}, allow_nil?: false)
    attribute(:import_frequency, :string)
    attribute(:enabled, :boolean, default: true, allow_nil?: false)

    # Per-stream sync controls
    attribute(:sync_settings, :map, default: %{}, allow_nil?: false)

    # Import configuration defaults
    attribute(:import_config, :map, default: %{}, allow_nil?: false)

    # Connection health tracking
    attribute(:health_status, :atom,
      constraints: [one_of: [:healthy, :degraded, :unhealthy, :setup_failed, :unknown]],
      default: :unknown,
      allow_nil?: false
    )

    attribute(:last_health_check_at, :utc_datetime_usec)
    attribute(:last_success_at, :utc_datetime_usec)
    attribute(:last_failure_at, :utc_datetime_usec)
    attribute(:consecutive_failures, :integer, default: 0, allow_nil?: false)
    attribute(:first_successful_sync_at, :utc_datetime_usec)
    attribute(:last_error_class, :string)
    attribute(:last_sync_error, :string)

    timestamps(type: :utc_datetime_usec)
  end

  identities do
    identity(:tenant_connector_connection, [:tenant_id, :connector, :connection_id])
  end

  relationships do
    belongs_to(:tenant, Backfill.Resources.Tenant,
      attribute_type: :uuid,
      source_attribute: :tenant_id
    )

    # Note: secret_ref is a grouping UUID for tenant_secrets.ref, not a foreign key
    # Multiple TenantSecrets can share the same ref value
    has_many :secrets, Backfill.Resources.TenantSecret do
      source_attribute(:secret_ref)
      destination_attribute(:ref)
    end
  end

  actions do
    defaults([:read, :destroy])

    create :create do
      primary?(true)

      accept([
        :connector,
        :connection_id,
        :account_id,
        :label,
        :secret_ref,
        :config,
        :sync_settings,
        :import_config,
        :import_frequency,
        :enabled
      ])

      change(fn changeset, _context ->
        connector = Ash.Changeset.get_attribute(changeset, :connector)

        sync_settings =
          Ash.Changeset.get_attribute(changeset, :sync_settings)
          |> normalize_sync_settings(connector)

        import_config =
          Ash.Changeset.get_attribute(changeset, :import_config)
          |> normalize_import_config(connector)

        changeset
        |> Ash.Changeset.change_attribute(:sync_settings, sync_settings)
        |> Ash.Changeset.change_attribute(:import_config, import_config)
      end)
    end

    update :update do
      primary?(true)

      accept([
        :connector,
        :connection_id,
        :account_id,
        :label,
        :secret_ref,
        :config,
        :sync_settings,
        :import_config,
        :import_frequency,
        :enabled,
        :health_status,
        :last_health_check_at,
        :last_success_at,
        :last_failure_at,
        :consecutive_failures,
        :first_successful_sync_at,
        :last_error_class,
        :last_sync_error
      ])
    end

    # Dedicated action for updating health status after sync attempts
    update :update_health do
      accept([
        :health_status,
        :last_health_check_at,
        :last_success_at,
        :last_failure_at,
        :consecutive_failures,
        :first_successful_sync_at,
        :last_error_class,
        :last_sync_error
      ])
    end

    # Action to mark a successful sync
    update :record_successful_sync do
      accept([])
      require_atomic?(false)

      change(fn changeset, _context ->
        now = DateTime.utc_now()
        connection = changeset.data

        changeset
        |> Ash.Changeset.change_attribute(:health_status, :healthy)
        |> Ash.Changeset.change_attribute(:last_health_check_at, now)
        |> Ash.Changeset.change_attribute(:last_success_at, now)
        |> Ash.Changeset.change_attribute(:consecutive_failures, 0)
        |> Ash.Changeset.change_attribute(:last_failure_at, nil)
        |> Ash.Changeset.change_attribute(:last_error_class, nil)
        |> Ash.Changeset.change_attribute(:last_sync_error, nil)
        |> Ash.Changeset.change_attribute(
          :first_successful_sync_at,
          connection.first_successful_sync_at || now
        )
      end)
    end

    # Action to record a failed sync
    update :record_failed_sync do
      accept([:last_error_class, :last_sync_error])
      require_atomic?(false)

      change(fn changeset, _context ->
        connection = changeset.data
        failures = connection.consecutive_failures + 1
        is_setup_failure = is_nil(connection.first_successful_sync_at)

        # Determine health status based on consecutive failures
        new_status =
          cond do
            is_setup_failure && failures >= 1 -> :setup_failed
            failures >= 5 -> :unhealthy
            failures >= 3 -> :degraded
            true -> :healthy
          end

        changeset
        |> Ash.Changeset.change_attribute(:health_status, new_status)
        |> Ash.Changeset.change_attribute(:last_health_check_at, DateTime.utc_now())
        |> Ash.Changeset.change_attribute(:last_failure_at, DateTime.utc_now())
        |> Ash.Changeset.change_attribute(:consecutive_failures, failures)
      end)
    end
  end

  # ---------------------------------------------------------------------------
  # Defaults & normalization
  # ---------------------------------------------------------------------------

  defp normalize_sync_settings(nil, connector), do: default_sync_settings(connector)

  defp normalize_sync_settings(%{} = map, connector) when map_size(map) == 0,
    do: default_sync_settings(connector)

  defp normalize_sync_settings(%{} = map, connector) do
    defaults = default_sync_settings(connector)
    Map.merge(defaults, map)
  end

  defp normalize_import_config(nil, connector), do: default_import_config(connector)

  defp normalize_import_config(%{} = map, connector) when map_size(map) == 0,
    do: default_import_config(connector)

  defp normalize_import_config(%{} = map, connector) do
    defaults = default_import_config(connector)
    Map.merge(defaults, map)
  end

  defp default_sync_settings("stripe") do
    %{
      "invoices" => %{"enabled" => true, "frequency" => "daily", "backfill_on_connect" => true},
      "customers" => %{"enabled" => true, "frequency" => "daily", "backfill_on_connect" => true},
      "charges" => %{"enabled" => true, "frequency" => "hourly", "backfill_on_connect" => true},
      "payment_intents" => %{
        "enabled" => true,
        "frequency" => "hourly",
        "backfill_on_connect" => true
      }
    }
  end

  defp default_sync_settings("quickbooks") do
    %{
      "accounts" => %{"enabled" => true, "frequency" => "daily", "backfill_on_connect" => true},
      "items" => %{"enabled" => true, "frequency" => "daily", "backfill_on_connect" => true},
      "customers" => %{"enabled" => true, "frequency" => "daily", "backfill_on_connect" => true},
      "invoices" => %{"enabled" => true, "frequency" => "daily", "backfill_on_connect" => true},
      "payments" => %{"enabled" => true, "frequency" => "daily", "backfill_on_connect" => true},
      "sales_receipts" => %{
        "enabled" => true,
        "frequency" => "daily",
        "backfill_on_connect" => true
      }
    }
  end

  defp default_sync_settings(_connector), do: %{}

  defp default_import_config("stripe") do
    %{
      "date_field" => "updated_at",
      "default_lookback_days" => 7,
      "max_items_per_run" => 5_000
    }
  end

  defp default_import_config("quickbooks") do
    %{
      "date_field" => "updated_at",
      "default_lookback_days" => 7,
      "max_items_per_run" => 5_000
    }
  end

  defp default_import_config("stripe_financial_connections") do
    %{
      "date_field" => "posted_at",
      "max_items_per_run" => 10_000
      # import_start_date should be set by user when configuring the connection
    }
  end

  defp default_import_config("csv_bank_import") do
    %{
      "date_field" => "posted_at",
      "max_items_per_run" => 10_000
      # import_start_date should be set by user when uploading
    }
  end

  defp default_import_config(_connector), do: %{}
end
