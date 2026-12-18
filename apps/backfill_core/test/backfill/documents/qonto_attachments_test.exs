# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Documents.QontoAttachmentsTest do
  use Backfill.DataCase, async: false
  use Oban.Testing, repo: Backfill.Repo

  alias Backfill.Documents.{Deposit, QontoAttachments}
  alias Backfill.Resources.Finance.{BankAccount, BankTransaction}
  alias Backfill.TenantsFixtures

  @pdf "%PDF-1.4\nFacture OVH\n"

  setup do
    previous = Application.get_env(:backfill, Backfill.MistralClient)
    Application.put_env(:backfill, Backfill.MistralClient, api_key: "synthetic-key")

    on_exit(fn ->
      if previous,
        do: Application.put_env(:backfill, Backfill.MistralClient, previous),
        else: Application.delete_env(:backfill, Backfill.MistralClient)
    end)

    tenant = TenantsFixtures.tenant_fixture()

    account =
      Ash.create!(
        BankAccount,
        %{
          tenant_id: tenant.id,
          source_system: "qonto",
          source_id: "acc-#{System.unique_integer([:positive])}",
          institution_name: "Qonto",
          name: "Compte principal",
          account_type: "checking",
          currency: "EUR"
        },
        tenant: tenant.id
      )

    %{tenant: tenant, account: account}
  end

  test "deposits each attachment of a transaction, linked to it", %{tenant: t, account: a} do
    txn = transaction!(t, a, "tx-1", 1, ~U[2026-12-01 10:00:00Z])
    assert [%{id: id}] = QontoAttachments.pending(t.id, 10)
    assert id == txn.id

    assert {:ok, %{created: 1, linked: 0}} =
             QontoAttachments.import(t, txn, lister([attachment("att-1")]), &download/1)

    upload = Deposit.get_by_external_reference(t, "qonto:att-1")
    assert upload.filename == "facture-att-1.pdf"

    assert upload.meta["qonto"] == %{
             "attachment_ids" => ["att-1"],
             "bank_transaction_id" => txn.id,
             "settled_on" => "2026-12-01"
           }

    assert QontoAttachments.pending(t.id, 10) == []
  end

  test "a file already in the company is linked, never deposited twice", %{tenant: t, account: a} do
    {:created, existing} = Deposit.deposit(t, deposit_attrs("mail:abc:facture.pdf"), actor(t))
    txn = transaction!(t, a, "tx-2", 1, ~U[2026-12-02 10:00:00Z])

    assert {:ok, %{created: 0, linked: 1}} =
             QontoAttachments.import(t, txn, lister([attachment("att-2")]), fn _ ->
               {:ok, @pdf}
             end)

    assert Deposit.get_by_external_reference(t, "qonto:att-2") == nil
    linked = Deposit.get(t, existing.id)
    assert linked.meta["qonto"]["attachment_ids"] == ["att-2"]
    assert linked.meta["qonto"]["bank_transaction_id"] == txn.id
    assert QontoAttachments.pending(t.id, 10) == []
  end

  test "a second run adds nothing", %{tenant: t, account: a} do
    txn = transaction!(t, a, "tx-3", 1, ~U[2026-12-03 10:00:00Z])
    list = lister([attachment("att-3")])
    assert {:ok, %{created: 1}} = QontoAttachments.import(t, txn, list, &download/1)
    assert {:ok, %{created: 0, linked: 0}} = QontoAttachments.import(t, txn, list, &download/1)
    assert QontoAttachments.since(t.id, ~D[2026-01-01]) |> length() == 1
  end

  test "a download that fails leaves the transaction pending", %{tenant: t, account: a} do
    txn = transaction!(t, a, "tx-4", 1, ~U[2026-12-04 10:00:00Z])
    failing = fn _url -> {:error, :download_failed} end

    assert {:error, :download_failed} =
             QontoAttachments.import(t, txn, lister([attachment("att-4")]), failing)

    assert [%{id: id}] = QontoAttachments.pending(t.id, 10)
    assert id == txn.id
  end

  test "transactions without attachments are never pending", %{tenant: t, account: a} do
    transaction!(t, a, "tx-5", 0, ~U[2026-12-05 10:00:00Z])
    assert QontoAttachments.pending(t.id, 10) == []
  end

  test "since/2 keeps the attachments of operations on or after the date",
       %{tenant: t, account: a} do
    old = transaction!(t, a, "tx-6", 1, ~U[2026-11-30 23:00:00Z])
    new = transaction!(t, a, "tx-7", 1, ~U[2026-12-10 08:00:00Z])
    {:ok, _} = QontoAttachments.import(t, old, lister([attachment("att-6")]), &download/1)
    {:ok, _} = QontoAttachments.import(t, new, lister([attachment("att-7")]), &download/1)

    assert [upload] = QontoAttachments.since(t.id, ~D[2026-12-01])
    assert upload.meta["external_reference"] == "qonto:att-7"
  end

  test "only https attachment hosts of Qonto or its storage are downloaded" do
    assert QontoAttachments.allowed_url?("https://qonto.s3.eu-west-3.amazonaws.com/a?x=1")
    assert QontoAttachments.allowed_url?("https://files.qonto.com/a")
    refute QontoAttachments.allowed_url?("http://qonto.s3.amazonaws.com/a")
    refute QontoAttachments.allowed_url?("https://amazonaws.com.evil.example/a")
    refute QontoAttachments.allowed_url?("https://169.254.169.254/latest")
  end

  defp transaction!(tenant, account, source_id, count, posted_at) do
    Ash.create!(
      BankTransaction,
      %{
        tenant_id: tenant.id,
        bank_account_id: account.id,
        source_system: "qonto",
        source_id: source_id,
        amount: Decimal.new("-42.12"),
        currency: "EUR",
        posted_at: posted_at,
        description: "OVH SAS",
        transaction_type: "expense",
        status: :pending,
        metadata: %{"nativeMetadata" => %{"qonto" => %{"attachmentCount" => count}}}
      },
      tenant: tenant.id
    )
  end

  defp attachment(id) do
    %{
      id: id,
      file_name: "facture-#{id}.pdf",
      content_type: "application/pdf",
      url: "https://qonto.s3.eu-west-3.amazonaws.com/#{id}"
    }
  end

  defp lister(attachments), do: fn _txn -> {:ok, attachments} end
  defp download(url), do: {:ok, @pdf <> url}

  defp actor(tenant),
    do: %Backfill.Actor{user: nil, tenant_user: nil, tenant: tenant, role: :admin}

  defp deposit_attrs(ref) do
    %{
      filename: "facture.pdf",
      content_type: "application/pdf",
      content: @pdf,
      external_reference: ref
    }
  end
end
