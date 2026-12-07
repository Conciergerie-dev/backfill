# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Mix.Tasks.Backfill.Fx.RevaluationTest do
  use Backfill.DataCase, async: false

  import Backfill.ApiClientsFixtures
  import Backfill.TenantsFixtures
  import ExUnit.CaptureIO

  alias Backfill.Domains.{Finance, Ledger}
  alias Backfill.Money.CurrencyCapability
  alias Backfill.Resources.Finance.FxRevaluationRequest
  alias Backfill.Tenants

  @moduletag sandbox_isolation: "SERIALIZABLE"
  @task Mix.Tasks.Backfill.Fx.Revaluation

  setup do
    tenant = tenant_fixture(%{functional_currency: "USD", with_default_chart: true})

    Enum.each([:foreign_documents, :foreign_posting, :multi_currency], fn capability ->
      {:ok, _tenant} = CurrencyCapability.transition(tenant.id, capability)
    end)

    tenant = Tenants.get_tenant!(tenant.id)
    accounts = Ledger.list_canonical_accounts!(authorize?: false, tenant: tenant.id)
    accounts = Map.new(accounts, &{&1.slot, &1})
    client = api_client_fixture(%{tenant: tenant})

    Ledger.create_journal_entry!(
      %{
        tenant_id: tenant.id,
        entry_date: ~D[2026-07-10],
        status: :posted,
        currency: "EUR",
        primary_transaction_currency: "EUR",
        functional_currency: "USD",
        currency_schema_version: 1,
        currency_conversion_status: :complete,
        lines: [
          foreign_line(tenant.id, accounts["ar"].id, 1, :debit),
          foreign_line(tenant.id, accounts["revenue"].id, 2, :credit)
        ]
      },
      authorize?: false,
      tenant: tenant.id
    )

    Finance.create_exchange_rate!(
      %{
        tenant_id: tenant.id,
        rate_date: ~D[2026-07-31],
        from_currency: "EUR",
        to_currency: "USD",
        rate: Decimal.new("1.20"),
        rate_type: :closing,
        source: "manual",
        source_reference: "cli-closing-rate",
        observed_at: ~U[2026-07-31 12:00:00Z]
      },
      authorize?: false,
      tenant: tenant.id
    )

    previous_token = System.get_env("BACKFILL_FX_OPERATOR_TOKEN")
    previous_command = System.get_env("BACKFILL_FX_COMMAND_ID")

    on_exit(fn ->
      restore_env("BACKFILL_FX_OPERATOR_TOKEN", previous_token)
      restore_env("BACKFILL_FX_COMMAND_ID", previous_command)
    end)

    {:ok, tenant: tenant, client: client}
  end

  test "supported --post command authenticates only from the environment", %{
    tenant: tenant,
    client: client
  } do
    System.put_env("BACKFILL_FX_OPERATOR_TOKEN", client.token)
    System.put_env("BACKFILL_FX_COMMAND_ID", "cli-occurrence-2026-07-31")
    Mix.Task.reenable("backfill.fx.revaluation")

    argv = ["--tenant", tenant.id, "--period-end", "2026-07-31", "--post"]
    refute Enum.any?(argv, &String.contains?(&1, client.token))

    output = capture_io(fn -> @task.run(argv) end)
    assert output =~ "FX revaluation post tenant=#{tenant.id} period_end=2026-07-31"
    assert output =~ "posted=1 failed=0"

    request =
      Repo.with_tenant(tenant.id, fn ->
        Repo.get_by!(FxRevaluationRequest, tenant_id: tenant.id)
      end)

    assert request.api_client_id == client.id
    assert request.source_evidence["command"]["task"] == "mix backfill.fx.revaluation"

    assert request.source_evidence["command"]["arguments"] == %{
             "period_end" => "2026-07-31",
             "post" => true,
             "tenant" => tenant.id
           }

    refute Jason.encode!(request.source_evidence) =~ client.token
  end

  test "rejects bearer credentials on argv without echoing them", %{tenant: tenant} do
    secret = "bf_live_process_list_secret"
    Mix.Task.reenable("backfill.fx.revaluation")

    error =
      assert_raise Mix.Error, fn ->
        capture_io(fn ->
          @task.run([
            "--tenant",
            tenant.id,
            "--period-end",
            "2026-07-31",
            "--post",
            "--operator-token=#{secret}"
          ])
        end)
      end

    assert Exception.message(error) =~ "credentials are forbidden on argv"
    refute Exception.message(error) =~ secret

    refute Repo.with_tenant(tenant.id, fn ->
             Repo.exists?(from(r in FxRevaluationRequest, where: r.tenant_id == ^tenant.id))
           end)
  end

  defp foreign_line(tenant_id, account_id, line_number, side) do
    %{
      tenant_id: tenant_id,
      account_id: account_id,
      line_number: line_number,
      transaction_currency: "EUR",
      functional_currency: "USD",
      exchange_rate: Decimal.new("1.10"),
      exchange_rate_date: ~D[2026-07-10],
      exchange_rate_source: "original",
      valuation_basis: :historical,
      dimensions: %{"exposure_reference" => "inv-cli"}
    }
    |> put_side(side)
  end

  defp put_side(line, :debit) do
    Map.merge(line, %{
      debit_amount: Decimal.new("1000.00"),
      transaction_debit_amount: Decimal.new("1000.00"),
      functional_debit_amount: Decimal.new("1100.00")
    })
  end

  defp put_side(line, :credit) do
    Map.merge(line, %{
      credit_amount: Decimal.new("1000.00"),
      transaction_credit_amount: Decimal.new("1000.00"),
      functional_credit_amount: Decimal.new("1100.00")
    })
  end

  defp restore_env(name, nil), do: System.delete_env(name)
  defp restore_env(name, value), do: System.put_env(name, value)
end
