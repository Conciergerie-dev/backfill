# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.Finance.RecurringTemplateTest do
  use Backfill.DataCase, async: false

  alias Backfill.Domains.Finance
  alias Backfill.TenantsFixtures

  test "create computes the initial next_run_at from the schedule" do
    tenant = TenantsFixtures.tenant_fixture()

    template =
      create_template!(tenant,
        schedule: "0 9 * * *",
        start_date: ~D[2026-06-15]
      )

    assert template.next_run_at
    assert DateTime.to_date(template.next_run_at) == ~D[2026-06-15]
  end

  test "due returns only active templates whose next_run_at has passed" do
    tenant = TenantsFixtures.tenant_fixture()
    now = ~U[2026-06-24 12:00:00Z]

    due =
      create_template!(tenant,
        name: "Due",
        next_run_at: DateTime.add(now, -60, :second)
      )

    _future =
      create_template!(tenant,
        name: "Future",
        next_run_at: DateTime.add(now, 60, :second)
      )

    _paused =
      create_template!(tenant,
        name: "Paused",
        active: false,
        next_run_at: DateTime.add(now, -60, :second)
      )

    assert {:ok, templates} =
             Finance.list_due_recurring_templates(now, tenant: tenant.id, authorize?: false)

    assert Enum.map(templates, & &1.id) == [due.id]
  end

  test "record_run increments count and deactivates after max occurrences" do
    tenant = TenantsFixtures.tenant_fixture()

    template =
      create_template!(tenant,
        end_type: :after_count,
        max_occurrences: 1,
        next_run_at: ~U[2026-06-24 12:00:00Z]
      )

    assert {:ok, updated} =
             Finance.record_recurring_run(
               template,
               %{
                 last_run_at: ~U[2026-06-24 12:01:00Z],
                 next_run_at: ~U[2026-07-24 12:00:00Z]
               },
               tenant: tenant.id,
               authorize?: false
             )

    assert updated.occurrence_count == 1
    refute updated.active
    assert is_nil(updated.next_run_at)
  end

  defp create_template!(tenant, opts) do
    attrs =
      %{
        name: Keyword.get(opts, :name, "Monthly Invoice"),
        entity_type: Keyword.get(opts, :entity_type, :invoice),
        mode: Keyword.get(opts, :mode, :scheduled),
        schedule: Keyword.get(opts, :schedule, "0 9 1 * *"),
        payload: Keyword.get(opts, :payload, invoice_payload()),
        next_run_at: Keyword.get(opts, :next_run_at),
        start_date: Keyword.get(opts, :start_date),
        end_type: Keyword.get(opts, :end_type, :never),
        end_date: Keyword.get(opts, :end_date),
        max_occurrences: Keyword.get(opts, :max_occurrences),
        active: Keyword.get(opts, :active, true)
      }
      |> Enum.reject(fn {_key, value} -> is_nil(value) end)
      |> Map.new()

    Finance.create_recurring_template!(attrs, tenant: tenant.id, authorize?: false)
  end

  defp invoice_payload do
    %{
      "currency" => "USD",
      "total_amount" => "120.00",
      "lines" => [
        %{"amount" => "120.00", "description" => "Monthly service"}
      ]
    }
  end
end
