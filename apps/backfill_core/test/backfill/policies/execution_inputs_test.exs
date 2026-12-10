# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Policies.ExecutionInputsTest do
  use ExUnit.Case, async: true

  alias Backfill.LedgerCI.{CanonicalJSON, ExecutionManifests}
  alias Backfill.Policies.{ExecutionInputs, InvoicePack, Registry}

  @policy_id "a1b2c3d4-e5f6-4a5b-8c9d-0e1f2a3b4c5d"

  test "hydrates a JSON-round-tripped manifest into query-free policy inputs" do
    manifest =
      manifest_inputs()
      |> ExecutionManifests.build_components()
      |> Jason.encode!()
      |> Jason.decode!()

    canonical_version = %{
      tenant_id: "10000000-0000-0000-0000-000000000001",
      currency: "CAD"
    }

    assert CanonicalJSON.sha256(manifest["config_component"]) == manifest["config_hash"]
    assert CanonicalJSON.sha256(manifest["code_component"]) == manifest["code_hash"]
    assert CanonicalJSON.sha256(manifest["clock_component"]) == manifest["clock_hash"]

    assert {:ok, prepared} = ExecutionInputs.from_manifest(manifest, canonical_version)
    assert prepared.policy_meta.id == @policy_id
    assert prepared.policy_meta.module == InvoicePack
    assert prepared.policy_meta.priority == 17
    assert prepared.policy_meta.exclusive
    assert prepared.execution_config.planner_input?
    assert prepared.execution_config.posting_mode == :auto_post
    assert prepared.execution_config.currency_capability == :foreign_posting
    assert prepared.execution_config.period_lock.books_closed_through == ~D[2026-06-30]

    assert %{
             revenue_account_id: "40000000-0000-0000-0000-000000000001"
           } = prepared.execution_config.item_cache["sku-1"]

    assert [%{type: :enum} = dimension] = prepared.execution_config.dimension_definitions
    assert get_in(dimension, [:values, Access.at(0), "value"]) == "west"

    assert [%{rate_date: ~D[2026-07-17], rate: rate, rate_type: :spot}] =
             prepared.execution_config.exchange_rates

    assert Decimal.equal?(rate, "0.75")
  end

  test "the manifest carries vat_settings to the policy inputs" do
    manifest =
      manifest_inputs()
      |> put_in([:tenant, :vat_settings], %{"deduction" => "partial", "coefficient" => "60"})
      |> ExecutionManifests.build_components()
      |> Jason.encode!()
      |> Jason.decode!()

    assert {:ok, prepared} =
             ExecutionInputs.from_manifest(manifest, %{
               tenant_id: "10000000-0000-0000-0000-000000000001",
               currency: "CAD"
             })

    assert prepared.execution_config.tenant_settings.vat_settings ==
             %{"deduction" => "partial", "coefficient" => "60"}
  end

  test "a manifest captured without vat_settings replays with vat_settings nil" do
    manifest = ExecutionManifests.build_components(manifest_inputs())

    config =
      update_in(manifest.config_component, ["tenant_settings"], &Map.delete(&1, "vat_settings"))

    config_hash = CanonicalJSON.sha256(config)

    composite_hash =
      CanonicalJSON.sha256(%{
        "schema_version" => manifest.schema_version,
        "config_hash" => config_hash,
        "code_hash" => manifest.code_hash,
        "clock_hash" => manifest.clock_hash
      })

    old = %{
      manifest
      | config_component: config,
        config_hash: config_hash,
        composite_hash: composite_hash
    }

    assert {:ok, prepared} =
             ExecutionInputs.from_manifest(old, %{
               tenant_id: "10000000-0000-0000-0000-000000000001",
               currency: "CAD"
             })

    assert prepared.execution_config.tenant_settings.vat_settings == nil
  end

  test "rejects a component changed after its hashes were captured" do
    manifest = ExecutionManifests.build_components(manifest_inputs())
    tampered = put_in(manifest, [:config_component, "policy", "posting_mode"], :require_approval)

    assert {:error, :execution_manifest_hash_mismatch} =
             ExecutionInputs.from_manifest(tampered, %{
               tenant_id: "10000000-0000-0000-0000-000000000001",
               currency: "CAD"
             })
  end

  test "rejects unsupported manifest schema versions before hydration" do
    manifest =
      manifest_inputs()
      |> ExecutionManifests.build_components()
      |> Map.put(:schema_version, 2)

    assert {:error, {:unsupported_execution_manifest_schema_version, 2}} =
             ExecutionInputs.from_manifest(manifest, %{
               tenant_id: "10000000-0000-0000-0000-000000000001",
               currency: "CAD"
             })

    assert {:error, {:unsupported_execution_manifest_schema_version, nil}} =
             manifest
             |> Map.delete(:schema_version)
             |> ExecutionInputs.from_manifest(%{
               tenant_id: "10000000-0000-0000-0000-000000000001",
               currency: "CAD"
             })
  end

  test "module resolution is restricted to the built-in registry" do
    assert {:ok, InvoicePack} = Registry.module_from_name("Backfill.Policies.InvoicePack")
    assert {:error, :policy_module_not_found} = Registry.module_from_name("Elixir.String")
    assert {:error, :policy_module_not_found} = Registry.module_from_name("future-module")
  end

  defp manifest_inputs do
    %{
      canonical_version: %{},
      policy_meta: %{
        exclusive: true,
        id: @policy_id,
        module: InvoicePack,
        policy_config: %{"recognition" => "delivery"},
        priority: 17
      },
      tenant: %{
        approval_settings: %{},
        books_closed_through: ~D[2026-06-30],
        closing_date_enforcement: :hard_block,
        currency_capability: :foreign_posting,
        dimension_settings: %{},
        functional_currency: "USD",
        posting_mode: :auto_post,
        timezone: "Etc/UTC"
      },
      posting_mode: :auto_post,
      account_map: %{
        "revenue" => %{id: "50000000-0000-0000-0000-000000000001", code: nil}
      },
      posting_rules: [],
      item_assignments: [
        %{
          id: "30000000-0000-0000-0000-000000000001",
          source_id: "sku-1",
          revenue_account_id: "40000000-0000-0000-0000-000000000001"
        }
      ],
      dimension_definitions: [
        %{
          id: "60000000-0000-0000-0000-000000000001",
          key: "region",
          type: :enum,
          required_scopes: ["invoice"],
          config: %{"use_value_set" => true},
          values: [%{id: "70000000-0000-0000-0000-000000000001", value: "west"}]
        }
      ],
      exchange_rates: [
        %{
          id: "80000000-0000-0000-0000-000000000001",
          rate_date: ~D[2026-07-17],
          from_currency: "CAD",
          to_currency: "USD",
          rate: Decimal.new("0.75"),
          rate_type: :spot,
          source: "manual",
          source_reference: "rate-1",
          observed_at: ~U[2026-07-17 12:00:00Z],
          supersedes_rate_id: nil
        }
      ],
      extension_versions: []
    }
  end
end
