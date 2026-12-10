# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.LedgerCI.ExecutionManifestsTest do
  use Backfill.DataCase, async: false

  alias Backfill.Domains.{Finance, Ledger}
  alias Backfill.LedgerCI.ExecutionManifests
  alias Backfill.Policies
  alias Backfill.PoliciesFixtures
  alias Backfill.Resources.Finance.Item
  alias Backfill.TenantsFixtures

  test "identical resolved inputs produce identical component and composite hashes" do
    inputs = manifest_inputs()

    first = ExecutionManifests.build_components(inputs)
    second = ExecutionManifests.build_components(inputs)

    assert first.config_hash == second.config_hash
    assert first.code_hash == second.code_hash
    assert first.clock_hash == second.clock_hash
    assert first.composite_hash == second.composite_hash
    assert byte_size(first.composite_hash) == 64
  end

  test "configuration and clock convention changes alter only their component and the composite" do
    baseline = ExecutionManifests.build_components(manifest_inputs())

    config_changed =
      manifest_inputs()
      |> put_in([:policy_meta, :policy_config], %{posting_mode: :require_approval})
      |> ExecutionManifests.build_components()

    clock_changed =
      manifest_inputs()
      |> put_in([:tenant, :timezone], "America/Los_Angeles")
      |> ExecutionManifests.build_components()

    refute baseline.config_hash == config_changed.config_hash
    assert baseline.code_hash == config_changed.code_hash
    assert baseline.clock_hash == config_changed.clock_hash
    refute baseline.composite_hash == config_changed.composite_hash

    assert baseline.config_hash == clock_changed.config_hash
    assert baseline.code_hash == clock_changed.code_hash
    refute baseline.clock_hash == clock_changed.clock_hash
    refute baseline.composite_hash == clock_changed.composite_hash
  end

  test "changing vat_settings changes the config hash" do
    baseline = ExecutionManifests.build_components(manifest_inputs())

    changed =
      manifest_inputs()
      |> put_in([:tenant, :vat_settings], %{"deduction" => "full"})
      |> ExecutionManifests.build_components()

    refute baseline.config_hash == changed.config_hash
    assert changed.config_component["tenant_settings"]["vat_settings"] == %{"deduction" => "full"}
  end

  test "document dates do not change the configuration-epoch manifest hash" do
    baseline = ExecutionManifests.build_components(manifest_inputs())

    different_document_clock =
      manifest_inputs()
      |> put_in([:canonical_version, :document_date], ~D[2027-01-02])
      |> put_in([:canonical_version, :effective_date], ~D[2027-01-03])
      |> put_in([:canonical_version, :recorded_at], ~U[2027-01-04 05:06:07Z])
      |> ExecutionManifests.build_components()

    assert baseline.config_hash == different_document_clock.config_hash
    assert baseline.code_hash == different_document_clock.code_hash
    assert baseline.clock_hash == different_document_clock.clock_hash
    assert baseline.composite_hash == different_document_clock.composite_hash
    refute Map.has_key?(baseline.clock_component, "document_date")
    refute Map.has_key?(baseline.clock_component, "effective_date")
    refute Map.has_key?(baseline.clock_component, "recorded_at")
    refute Map.has_key?(baseline.clock_component, "posting_period")
  end

  test "two documents on different dates reuse one persisted manifest" do
    tenant = TenantsFixtures.tenant_fixture()

    policy_meta = %{
      id: "10000000-0000-0000-0000-000000000001",
      module: Backfill.Policies.Engine,
      policy_config: %{posting_mode: :auto_post}
    }

    assert {:ok, %{manifest: first}} =
             ExecutionManifests.capture(
               canonical_version(~D[2026-07-17]),
               policy_meta,
               tenant,
               :auto_post
             )

    assert {:ok, %{manifest: second}} =
             ExecutionManifests.capture(
               canonical_version(~D[2027-01-03]),
               policy_meta,
               tenant,
               :auto_post
             )

    assert first.id == second.id
    assert first.composite_hash == second.composite_hash
  end

  test "extension content digest is independent of map insertion order" do
    left =
      ExecutionManifests.extension_content_digest(
        %{"b.ex" => "b", "a.ex" => "a"},
        %{"b.beam" => "2", "a.beam" => "1"},
        %{"permissions" => ["ledger:read"], "entrypoint" => "A.run/1"}
      )

    right =
      ExecutionManifests.extension_content_digest(
        %{"a.ex" => "a", "b.ex" => "b"},
        %{"a.beam" => "1", "b.beam" => "2"},
        %{"entrypoint" => "A.run/1", "permissions" => ["ledger:read"]}
      )

    assert left == right
  end

  test "captures posting-rule insertion order and policy scheduling metadata" do
    tenant = TenantsFixtures.tenant_fixture()

    assert {:ok, rule} =
             Policies.create_policy(
               %{
                 tenant_id: tenant.id,
                 name: "Captured rule",
                 policy_type: "custom",
                 category: "custom",
                 status: "active",
                 policy_config: %{
                   "rule_type" => "category_match",
                   "conditions" => %{"category" => "Software"}
                 },
                 priority: 12,
                 exclusive: true
               },
               actor: PoliciesFixtures.policy_actor(tenant.id)
             )

    resolution =
      ExecutionManifests.resolve(
        canonical_version(~D[2026-07-17]),
        %{
          id: "10000000-0000-0000-0000-000000000001",
          module: Backfill.Policies.Engine,
          policy_config: %{},
          priority: 23,
          exclusive: true
        },
        tenant,
        :auto_post
      )

    assert [captured_rule] = resolution.components.config_component["posting_rules"]
    assert captured_rule["id"] == rule.id

    assert {:ok, captured_inserted_at, 0} =
             DateTime.from_iso8601(captured_rule["inserted_at"])

    assert DateTime.compare(captured_inserted_at, rule.inserted_at) == :eq
    assert resolution.components.config_component["policy"]["priority"] == 23
    assert resolution.components.config_component["policy"]["exclusive"]
  end

  test "captures item assignments referenced by legacy expense line_items" do
    tenant = TenantsFixtures.tenant_fixture()

    expense_account =
      Ledger.create_canonical_account!(
        %{
          tenant_id: tenant.id,
          name: "Purchased services",
          type: "expense",
          source_system: "test",
          source_id: "legacy-expense-account",
          active: true
        },
        tenant: tenant.id
      )

    item =
      Item
      |> Ash.Changeset.for_create(:create, %{
        tenant_id: tenant.id,
        source_system: "test",
        source_id: "legacy-expense-item",
        name: "Legacy expense item",
        item_type: :service,
        is_sold: false,
        is_purchased: true,
        expense_account_id: expense_account.id
      })
      |> Ash.create!(tenant: tenant.id)

    version =
      canonical_version(~D[2026-07-17])
      |> Map.put(:tenant_id, tenant.id)
      |> Map.put(:payload, %{
        "line_items" => [%{"product_id" => item.id, "amount" => "25.00"}]
      })

    resolution =
      ExecutionManifests.resolve(
        version,
        %{
          id: "10000000-0000-0000-0000-000000000001",
          module: Backfill.Policies.Engine,
          policy_config: %{}
        },
        tenant,
        :auto_post
      )

    assert resolution.execution_config.item_cache[item.id].expense_account_id ==
             expense_account.id

    assert [assignment] =
             resolution.components.config_component["item_account_assignments"]

    assert assignment["id"] == item.id
    assert assignment["expense_account_id"] == expense_account.id
  end

  test "captures only spot rates plus direct stale evidence" do
    tenant =
      TenantsFixtures.tenant_fixture(%{
        functional_currency: "USD",
        currency_capability: :foreign_posting
      })

    stale_spot =
      Finance.create_exchange_rate!(
        %{
          tenant_id: tenant.id,
          rate_date: ~D[2026-06-01],
          from_currency: "EUR",
          to_currency: "USD",
          rate: Decimal.new("1.10"),
          rate_type: :spot,
          source: "provider",
          source_reference: "stale-spot",
          observed_at: ~U[2026-06-01 12:00:00Z]
        },
        tenant: tenant.id,
        authorize?: false
      )

    closing =
      Finance.create_exchange_rate!(
        %{
          tenant_id: tenant.id,
          rate_date: ~D[2026-07-17],
          from_currency: "EUR",
          to_currency: "USD",
          rate: Decimal.new("1.12"),
          rate_type: :closing,
          source: "provider",
          source_reference: "closing",
          observed_at: ~U[2026-07-17 12:00:00Z]
        },
        tenant: tenant.id,
        authorize?: false
      )

    version = %{canonical_version(~D[2026-07-17]) | currency: "EUR"}

    resolution =
      ExecutionManifests.resolve(
        version,
        %{
          id: "10000000-0000-0000-0000-000000000001",
          module: Backfill.Policies.Engine,
          policy_config: %{}
        },
        tenant,
        :auto_post
      )

    assert [captured] = resolution.execution_config.exchange_rates
    assert captured.id == stale_spot.id
    assert captured.rate_type == :spot
    refute captured.id == closing.id
  end

  defp manifest_inputs do
    %{
      canonical_version: %{
        currency: "USD",
        document_date: ~D[2026-07-17],
        effective_date: ~D[2026-07-17],
        recorded_at: ~U[2026-07-17 12:00:00Z]
      },
      policy_meta: %{
        id: "10000000-0000-0000-0000-000000000001",
        module: Backfill.Policies.Engine,
        policy_config: %{posting_mode: :auto_post}
      },
      tenant: %{
        approval_settings: %{},
        books_closed_through: ~D[2026-06-30],
        closing_date_enforcement: :hard_block,
        currency_capability: :single_currency,
        dimension_settings: %{},
        functional_currency: "USD",
        posting_mode: :auto_post,
        timezone: "Etc/UTC"
      },
      posting_mode: :auto_post,
      account_map: %{
        "cash" => %{
          account_id: "20000000-0000-0000-0000-000000000001",
          account_code: nil
        }
      },
      posting_rules: [],
      item_assignments: [],
      dimension_definitions: [],
      exchange_rates: [],
      extension_versions: []
    }
  end

  defp canonical_version(date) do
    %{
      id: Ecto.UUID.generate(),
      document_id: Ecto.UUID.generate(),
      currency: "USD",
      document_date: date,
      effective_date: date,
      recorded_at: DateTime.new!(date, ~T[12:00:00], "Etc/UTC"),
      payload: %{}
    }
  end
end
