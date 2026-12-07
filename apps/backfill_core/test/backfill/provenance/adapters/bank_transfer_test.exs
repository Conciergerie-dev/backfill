# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.Adapters.BankTransferTest do
  use Backfill.DataCase, async: false

  alias Backfill.Domains.Ledger
  alias Backfill.Provenance.Adapters.BankTransfer
  alias Backfill.Provenance.Codecs.BankTransfer, as: BankTransferCodec

  import Backfill.TenantsFixtures

  setup do
    tenant = tenant_fixture()

    from_account = account!(tenant.id, "from")
    to_account = account!(tenant.id, "to")
    residual_account = account!(tenant.id, "residual", "expense", "other_expense")

    %{
      tenant: tenant,
      from_account: from_account,
      to_account: to_account,
      residual_account: residual_account
    }
  end

  test "authenticates exact tenant-owned account roles without account codes", context do
    payload = payload(context)

    assert {:ok, plan} =
             prepare_dependencies(context.tenant,
               provenance_payload: payload,
               provenance_document_exists?: false
             )

    reads = plan.entity_reads

    assert reads["from_account"]["id"] == context.from_account.id
    assert reads["to_account"]["id"] == context.to_account.id
    assert reads["residual_account"] == nil
    assert reads["fx"] == BankTransferCodec.fx_evidence(payload)
    refute Map.has_key?(reads["from_account"], "account_code")
    refute Map.has_key?(reads["to_account"], "account_code")
  end

  test "rejects same-account and cross-tenant account authority", context do
    assert {:error, :bank_transfer_accounts_must_be_distinct} =
             prepare_dependencies(context.tenant,
               provenance_payload:
                 payload(context, %{"to_account_id" => context.from_account.id}),
               provenance_document_exists?: false
             )

    other_tenant = tenant_fixture()
    Repo.put_tenant(other_tenant.id)
    other_account = account!(other_tenant.id, "other")
    Repo.put_tenant(context.tenant.id)

    assert {:error, :bank_transfer_account_dependency_invalid} =
             prepare_dependencies(context.tenant,
               provenance_payload: payload(context, %{"to_account_id" => other_account.id}),
               provenance_document_exists?: false
             )
  end

  test "binds residual account and normalized accepted-input FX evidence", context do
    payload =
      payload(context, %{
        "destination_amount" => "80.00",
        "destination_currency" => "eur",
        "exchange_rate" => Decimal.new("0.8000"),
        "residual_account_id" => context.residual_account.id,
        "residual_type" => "fee"
      })

    assert {:ok, plan} =
             prepare_dependencies(context.tenant,
               provenance_payload: payload,
               provenance_document_exists?: false
             )

    assert plan.entity_reads["residual_account"]["id"] == context.residual_account.id

    assert plan.entity_reads["fx"] == %{
             "authority" => "accepted_input",
             "destination_amount" => "80",
             "destination_currency" => "EUR",
             "exchange_rate" => "0.8",
             "mode" => "cross_currency",
             "source_amount" => "100",
             "source_currency" => "USD",
             "transfer_date" => "2026-07-31"
           }
  end

  test "rejects incomplete or non-positive cross-currency authority before persistence",
       context do
    base =
      payload(context, %{
        "destination_amount" => "80",
        "destination_currency" => "EUR",
        "exchange_rate" => "0.8",
        "residual_account_id" => context.residual_account.id,
        "residual_type" => "fx"
      })

    for {field, reason} <- [
          {"destination_amount", :bank_transfer_destination_amount_invalid},
          {"exchange_rate", :bank_transfer_exchange_rate_invalid},
          {"residual_account_id", :bank_transfer_residual_account_id_required}
        ] do
      assert {:error, ^reason} =
               prepare_dependencies(context.tenant,
                 provenance_payload: Map.put(base, field, nil),
                 provenance_document_exists?: false
               )
    end

    assert {:error, :bank_transfer_amount_invalid} =
             prepare_dependencies(context.tenant,
               provenance_payload: Map.put(base, "amount", "0"),
               provenance_document_exists?: false
             )
  end

  defp account!(tenant_id, suffix, type \\ "asset", sub_type \\ "bank") do
    Ledger.create_canonical_account!(
      %{
        tenant_id: tenant_id,
        source_system: "manual",
        source_id: "bank-transfer-adapter-#{suffix}-#{System.unique_integer([:positive])}",
        name: "BankTransfer #{suffix}",
        code: nil,
        type: type,
        sub_type: sub_type,
        active: true
      },
      tenant: tenant_id,
      authorize?: false
    )
  end

  defp payload(context, overrides \\ %{}) do
    Map.merge(
      %{
        "source_id" => "bank-transfer-#{System.unique_integer([:positive])}",
        "source_system" => "api",
        "connection_id" => nil,
        "amount" => "100",
        "currency" => "USD",
        "destination_amount" => nil,
        "destination_currency" => nil,
        "exchange_rate" => nil,
        "residual_account_id" => nil,
        "residual_type" => nil,
        "transfer_date" => "2026-07-31",
        "from_account_id" => context.from_account.id,
        "to_account_id" => context.to_account.id,
        "status" => "draft",
        "metadata" => %{}
      },
      overrides
    )
  end

  defp prepare_dependencies(tenant, opts) do
    Repo.with_tenant(tenant.id, fn -> BankTransfer.prepare_dependencies(tenant, opts) end)
  end
end
