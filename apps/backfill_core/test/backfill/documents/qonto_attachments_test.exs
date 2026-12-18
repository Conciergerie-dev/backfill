# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Documents.QontoAttachmentsTest do
  use Backfill.DataCase, async: false
  use Oban.Testing, repo: Backfill.Repo

  alias Backfill.Documents.{Deposit, QontoAttachments}
  alias Backfill.Repo
  alias Backfill.Resources.Finance.{BankAccount, BankTransaction}
  alias Backfill.Resources.Upload
  alias Backfill.TenantsFixtures
  import Ecto.Query
  import ExUnit.CaptureLog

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

    assert %{
             "attachment_ids" => ["att-1"],
             "bank_transaction_id" => txn_id,
             "settled_on" => "2026-12-01",
             "linked_at" => linked_at
           } = upload.meta["qonto"]

    assert txn_id == txn.id
    assert {:ok, %DateTime{}, 0} = DateTime.from_iso8601(linked_at)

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
    assert {:ok, %DateTime{}, 0} = DateTime.from_iso8601(linked.meta["qonto"]["linked_at"])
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

  test "a permanently refused attachment is skipped without blocking other valid attachments on the same transaction",
       %{tenant: t, account: a} do
    txn = transaction!(t, a, "tx-multi", 2, ~U[2026-12-04 10:00:00Z])

    attachments = [
      attachment("att-too-big"),
      %{attachment("att-evil") | url: "https://evil.example/a"},
      attachment("att-ok")
    ]

    downloader = fn
      "https://qonto.s3.eu-west-3.amazonaws.com/att-too-big" -> {:error, :attachment_too_large}
      "https://evil.example/a" -> {:error, :attachment_host_refused}
      url -> download(url)
    end

    log =
      capture_log(fn ->
        assert {:ok, %{created: 1, linked: 0, skipped: 2}} =
                 QontoAttachments.import(t, txn, lister(attachments), downloader)
      end)

    assert Deposit.get_by_external_reference(t, "qonto:att-ok") != nil
    assert Deposit.get_by_external_reference(t, "qonto:att-too-big") == nil
    assert Deposit.get_by_external_reference(t, "qonto:att-evil") == nil
    assert log =~ "att-too-big"
    assert log =~ "attachment_too_large"
    assert log =~ "att-evil"
    assert log =~ "attachment_host_refused"
    assert log =~ "tenant_id=#{t.id}"
    assert log =~ "bank_transaction_id=#{txn.id}"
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

  describe "linked_at and list/2" do
    test "linking a second attachment_id updates linked_at while preserving first transaction metadata",
         %{tenant: t, account: a} do
      txn1 = transaction!(t, a, "tx-link-1", 1, ~U[2026-10-01 10:00:00Z])
      txn2 = transaction!(t, a, "tx-link-2", 1, ~U[2026-12-10 10:00:00Z])
      same_bytes = fn _url -> {:ok, @pdf} end

      {:ok, %{created: 1}} =
        QontoAttachments.import(t, txn1, lister([attachment("att-l1")]), same_bytes)

      upload = Deposit.get_by_external_reference(t, "qonto:att-l1")

      # Backdate linked_at to verify re-import preserves it and a new attachment_id refreshes it
      old_linked_at = "2026-10-02T08:00:00Z"

      Repo.with_tenant(t.id, fn ->
        meta = put_in(upload.meta, ["qonto", "linked_at"], old_linked_at)
        from(u in Upload, where: u.id == ^upload.id) |> Repo.update_all(set: [meta: meta])
      end)

      {:ok, %{created: 0, linked: 0}} =
        QontoAttachments.import(t, txn1, lister([attachment("att-l1")]), same_bytes)

      assert Deposit.get(t, upload.id).meta["qonto"]["linked_at"] == old_linked_at

      {:ok, %{created: 0, linked: 1}} =
        QontoAttachments.import(t, txn2, lister([attachment("att-l2")]), same_bytes)

      updated = Deposit.get(t, upload.id)
      assert updated.meta["qonto"]["attachment_ids"] == ["att-l1", "att-l2"]
      assert updated.meta["qonto"]["bank_transaction_id"] == txn1.id
      assert updated.meta["qonto"]["settled_on"] == "2026-10-01"
      assert updated.meta["qonto"]["linked_at"] != old_linked_at
      assert {:ok, %DateTime{}, 0} = DateTime.from_iso8601(updated.meta["qonto"]["linked_at"])
    end

    test "list/2 filters by imported_since with inserted_at fallback, ignores non-Qonto uploads, and combines with since",
         %{tenant: t, account: a} do
      # Non-Qonto upload created today must never appear in Qonto listing
      {:created, _non_qonto} =
        Deposit.deposit(t, deposit_attrs("mail:non-qonto:facture.pdf"), actor(t))

      # Late-linked attachment on an old settled transaction
      old_txn = transaction!(t, a, "tx-old-settled", 1, ~U[2026-10-05 10:00:00Z])

      {:ok, _} =
        QontoAttachments.import(t, old_txn, lister([attachment("att-late")]), &download/1)

      late_upload = Deposit.get_by_external_reference(t, "qonto:att-late")

      Repo.with_tenant(t.id, fn ->
        meta = put_in(late_upload.meta, ["qonto", "linked_at"], "2026-12-18T02:10:00Z")

        from(u in Upload, where: u.id == ^late_upload.id)
        |> Repo.update_all(set: [meta: meta, inserted_at: ~U[2026-10-06 10:00:00.000000Z]])
      end)

      # Historical upload without linked_at, inserted recently -> included by inserted_at fallback
      hist_recent_txn = transaction!(t, a, "tx-hist-recent", 1, ~U[2026-12-15 10:00:00Z])

      {:ok, _} =
        QontoAttachments.import(
          t,
          hist_recent_txn,
          lister([attachment("att-hist-recent")]),
          &download/1
        )

      hist_recent = Deposit.get_by_external_reference(t, "qonto:att-hist-recent")

      Repo.with_tenant(t.id, fn ->
        meta = update_in(hist_recent.meta, ["qonto"], &Map.delete(&1, "linked_at"))

        from(u in Upload, where: u.id == ^hist_recent.id)
        |> Repo.update_all(set: [meta: meta, inserted_at: ~U[2026-12-18 00:05:00.000000Z]])
      end)

      # Historical upload without linked_at, inserted earlier -> excluded by inserted_at fallback
      hist_old_txn = transaction!(t, a, "tx-hist-old", 1, ~U[2026-12-16 10:00:00Z])

      {:ok, _} =
        QontoAttachments.import(
          t,
          hist_old_txn,
          lister([attachment("att-hist-old")]),
          &download/1
        )

      hist_old = Deposit.get_by_external_reference(t, "qonto:att-hist-old")

      Repo.with_tenant(t.id, fn ->
        meta = update_in(hist_old.meta, ["qonto"], &Map.delete(&1, "linked_at"))

        from(u in Upload, where: u.id == ^hist_old.id)
        |> Repo.update_all(set: [meta: meta, inserted_at: ~U[2026-12-17 23:59:59.000000Z]])
      end)

      by_imported =
        t.id
        |> QontoAttachments.list(imported_since: ~D[2026-12-18])
        |> Enum.map(& &1.id)

      assert by_imported == [late_upload.id, hist_recent.id]

      by_both =
        t.id
        |> QontoAttachments.list(since: ~D[2026-12-01], imported_since: ~D[2026-12-18])
        |> Enum.map(& &1.id)

      assert by_both == [hist_recent.id]

      by_since =
        t.id
        |> QontoAttachments.list(since: ~D[2026-12-01])
        |> Enum.map(& &1.id)

      assert by_since == [hist_old.id, hist_recent.id]
    end
  end

  test "only https attachment hosts of Qonto or its storage are downloaded" do
    assert QontoAttachments.allowed_url?("https://qonto.s3.eu-west-3.amazonaws.com/a?x=1")
    assert QontoAttachments.allowed_url?("https://files.qonto.com/a")
    refute QontoAttachments.allowed_url?("http://qonto.s3.amazonaws.com/a")
    refute QontoAttachments.allowed_url?("https://amazonaws.com.evil.example/a")
    refute QontoAttachments.allowed_url?("https://169.254.169.254/latest")
  end

  describe "missing_attachments/3" do
    test "selects Qonto outflows from the last 90 days across pending, posted and reconciled", %{
      tenant: t,
      account: a
    } do
      now = ~U[2026-12-18 02:00:00Z]

      pending_expense =
        transaction!(t, a, "tx-pending", 0, DateTime.add(now, -10, :day),
          transaction_type: "expense",
          status: :pending
        )

      posted_fee =
        transaction!(t, a, "tx-posted", 0, DateTime.add(now, -30, :day),
          transaction_type: "bank_fee",
          status: :posted
        )

      reconciled_expense =
        transaction!(t, a, "tx-reconciled", 0, DateTime.add(now, -89, :day),
          transaction_type: "expense",
          status: :reconciled
        )

      # Excluded from recheck: > 90 days, excluded status, other types, other source, already linked
      _too_old =
        transaction!(t, a, "tx-old", 0, DateTime.add(now, -91, :day),
          transaction_type: "expense",
          status: :pending
        )

      _excluded =
        transaction!(t, a, "tx-excluded", 0, DateTime.add(now, -5, :day),
          transaction_type: "expense",
          status: :excluded
        )

      for type <- ~w(deposit refund transfer_in transfer_out) do
        transaction!(t, a, "tx-#{type}", 0, DateTime.add(now, -5, :day),
          transaction_type: type,
          status: :pending
        )
      end

      _other_source =
        transaction!(t, a, "tx-mercury", 0, DateTime.add(now, -5, :day),
          source_system: "mercury",
          transaction_type: "expense",
          status: :pending
        )

      already_linked =
        transaction!(t, a, "tx-linked", 1, DateTime.add(now, -5, :day),
          transaction_type: "expense",
          status: :pending
        )

      {:ok, _} =
        QontoAttachments.import(
          t,
          already_linked,
          lister([attachment("att-linked")]),
          &download/1
        )

      ids =
        t.id
        |> QontoAttachments.missing_attachments(25, now: now)
        |> Enum.map(& &1.id)

      assert ids == [pending_expense.id, posted_fee.id, reconciled_expense.id]
    end

    test "paginates with a stable (posted_at, id) cursor including timestamp ties", %{
      tenant: t,
      account: a
    } do
      now = ~U[2026-12-18 02:00:00Z]
      tied_at = ~U[2026-12-10 12:00:00.123456Z]

      newest = transaction!(t, a, "tx-p1", 0, ~U[2026-12-15 09:00:00Z])
      tied_1 = transaction!(t, a, "tx-p2", 0, tied_at)
      tied_2 = transaction!(t, a, "tx-p3", 0, tied_at)
      tied_3 = transaction!(t, a, "tx-p4", 0, tied_at)
      oldest = transaction!(t, a, "tx-p5", 0, ~U[2026-11-20 09:00:00Z])

      expected_ids =
        [newest, tied_1, tied_2, tied_3, oldest]
        |> Enum.sort_by(&{DateTime.to_unix(&1.posted_at, :microsecond), &1.id}, :desc)
        |> Enum.map(& &1.id)

      page1 = QontoAttachments.missing_attachments(t.id, 2, now: now)
      assert length(page1) == 2

      cursor1 = List.last(page1)

      page2 =
        QontoAttachments.missing_attachments(t.id, 2,
          now: now,
          after: {cursor1.posted_at, cursor1.id}
        )

      assert length(page2) == 2

      cursor2 = List.last(page2)

      page3 =
        QontoAttachments.missing_attachments(t.id, 2,
          now: now,
          after: {cursor2.posted_at, cursor2.id}
        )

      assert length(page3) == 1

      cursor3 = List.last(page3)

      assert QontoAttachments.missing_attachments(t.id, 2,
               now: now,
               after: {cursor3.posted_at, cursor3.id}
             ) == []

      visited = Enum.map(page1 ++ page2 ++ page3, & &1.id)
      assert visited == expected_ids
      assert length(Enum.uniq(visited)) == 5
    end

    test "importing a late attachment leaves posted and reconciled BankTransaction rows untouched",
         %{tenant: t, account: a} do
      now = ~U[2026-12-18 02:00:00Z]

      posted =
        transaction!(t, a, "tx-late-posted", 0, DateTime.add(now, -20, :day),
          status: :posted,
          metadata: %{
            "bank_mutation_attempt_id" => "attempt-1",
            "nativeMetadata" => %{"qonto" => %{"attachmentCount" => 0}}
          }
        )

      reconciled =
        transaction!(t, a, "tx-late-reconciled", 0, DateTime.add(now, -40, :day),
          status: :reconciled,
          metadata: %{
            "bank_mutation_attempt_id" => "attempt-2",
            "nativeMetadata" => %{"qonto" => %{"attachmentCount" => 0}}
          }
        )

      assert {:ok, %{created: 1, linked: 0}} =
               QontoAttachments.import(t, posted, lister([attachment("att-late-1")]), &download/1)

      assert {:ok, %{created: 1, linked: 0}} =
               QontoAttachments.import(
                 t,
                 reconciled,
                 lister([attachment("att-late-2")]),
                 &download/1
               )

      assert Deposit.get_by_external_reference(t, "qonto:att-late-1") != nil
      assert Deposit.get_by_external_reference(t, "qonto:att-late-2") != nil
      assert QontoAttachments.missing_attachments(t.id, 25, now: now) == []

      for original <- [posted, reconciled] do
        reloaded = Repo.with_tenant(t.id, fn -> Repo.get!(BankTransaction, original.id) end)
        assert reloaded.metadata == original.metadata
        assert reloaded.updated_at == original.updated_at
        assert reloaded.status == original.status
      end
    end
  end

  defp transaction!(tenant, account, source_id, count, posted_at, opts \\ []) do
    metadata =
      Keyword.get(opts, :metadata, %{
        "nativeMetadata" => %{"qonto" => %{"attachmentCount" => count}}
      })

    txn =
      Ash.create!(
        BankTransaction,
        %{
          tenant_id: tenant.id,
          bank_account_id: account.id,
          source_system: Keyword.get(opts, :source_system, "qonto"),
          source_id: source_id,
          amount: Decimal.new("-42.12"),
          currency: "EUR",
          posted_at: posted_at,
          description: "OVH SAS",
          transaction_type: Keyword.get(opts, :transaction_type, "expense"),
          status: :pending,
          metadata: metadata
        },
        tenant: tenant.id
      )

    case Keyword.get(opts, :status, :pending) do
      :pending ->
        txn

      status ->
        Repo.with_tenant(tenant.id, fn ->
          from(bt in BankTransaction, where: bt.id == ^txn.id)
          |> Repo.update_all(set: [status: status])

          Repo.get!(BankTransaction, txn.id)
        end)
    end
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
