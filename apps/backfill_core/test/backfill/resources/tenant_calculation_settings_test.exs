# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.TenantCalculationSettingsTest do
  use Backfill.DataCase, async: true

  alias Backfill.Platform.CalculationSettings
  alias Backfill.Tenants
  alias Backfill.TenantsFixtures

  describe "calculation_settings attribute" do
    test "defaults to empty map on new tenant" do
      tenant = TenantsFixtures.tenant_fixture()
      assert tenant.calculation_settings == %{}
      assert CalculationSettings.get(tenant)["providers"] == %{}
    end

    test "can be set during create" do
      connection_id = Ecto.UUID.generate()

      settings = %{
        "providers" => %{"tax" => "avalara"},
        "provider_connections" => %{"tax" => connection_id}
      }

      tenant =
        TenantsFixtures.tenant_fixture(%{
          calculation_settings: settings
        })

      assert tenant.calculation_settings == settings
      assert CalculationSettings.provider(tenant, "tax") == "avalara"
      assert CalculationSettings.connection_id(tenant, "tax") == connection_id
    end

    test "can be updated with provider preferences" do
      tenant = TenantsFixtures.tenant_fixture()

      settings = %{
        "providers" => %{
          "address" => "lob",
          "shipping" => "shippo",
          "tax" => "taxjar"
        },
        "unresolved_conflict_behavior" => "block_save"
      }

      {:ok, updated} = Tenants.update_tenant(tenant, %{calculation_settings: settings})

      assert updated.calculation_settings == settings
      assert CalculationSettings.provider(updated, "address") == "lob"
      assert CalculationSettings.provider(updated, "shipping") == "shippo"
      assert CalculationSettings.provider(updated, "tax") == "taxjar"
      assert CalculationSettings.block_save_on_conflict?(updated)
    end

    test "ignores blank and unsupported provider preferences" do
      raw_settings = %{
        "providers" => %{
          "tax" => "",
          "shipping" => "shippo",
          "unknown" => "provider"
        }
      }

      settings = CalculationSettings.get(raw_settings)

      assert settings["providers"] == %{"shipping" => "shippo"}

      assert CalculationSettings.empty_available_providers() == %{
               "address" => [],
               "shipping" => [],
               "tax" => []
             }
    end
  end
end
