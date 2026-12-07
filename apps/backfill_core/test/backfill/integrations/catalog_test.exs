# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Integrations.CatalogTest do
  use ExUnit.Case, async: false

  alias Backfill.Connectors.Registry
  alias Backfill.Integrations.Catalog
  alias Backfill.Test.{BankConnector, SettingsConnector}

  setup do
    original = Application.get_env(:backfill_core, Registry, [])

    Application.put_env(:backfill_core, Registry, [
      {SettingsConnector,
       package_digest: String.duplicate("a", 64), source_revision: "catalog-fixture"}
    ])

    on_exit(fn -> Application.put_env(:backfill_core, Registry, original) end)
  end

  test "catalog exposes registered packages rather than retired TypeScript connectors" do
    connector = Catalog.get_connector("native_settings_bank")
    assert connector.name == "Native settings fixture"
    assert connector.runtime == :native
    assert :api_key in connector.capabilities
    assert Catalog.get_connector("shopify") == nil
    assert Catalog.get_connector("stripe") == nil
    assert Catalog.get_connector(:native_settings_bank) == connector
    assert Catalog.search("NATIVE SETTINGS") == [connector]
  end

  test "external package registration becomes discoverable without static catalog edits" do
    original = Application.get_env(:backfill_core, Registry)
    on_exit(fn -> Application.put_env(:backfill_core, Registry, original) end)

    Application.put_env(:backfill_core, Registry, [
      {BankConnector,
       package_digest: String.duplicate("a", 64), source_revision: "external-package"}
    ])

    assert [%{key: "native_boundary_bank", runtime: :native}] =
             Catalog.list_available_connectors()

    assert Catalog.counts_by_category() == %{inbound: 1, outbound: 0, accounting: 0}
  end
end
