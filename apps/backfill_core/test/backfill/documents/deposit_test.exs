# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Documents.DepositTest do
  use Backfill.DataCase, async: false
  use Oban.Testing, repo: Backfill.Repo

  alias Backfill.AccountsFixtures
  alias Backfill.Actor
  alias Backfill.Documents.{Deposit, Status}
  alias Backfill.Domains.Import
  alias Backfill.Resources.Upload
  alias Backfill.TenantsFixtures
  alias Backfill.Test.TenantRecords
  alias Backfill.Workers.DocumentExtractionWorker

  @ref "mail:3f2a9c:facture.pdf"

  setup do
    previous = Application.get_env(:backfill, Backfill.MistralClient)
    Application.put_env(:backfill, Backfill.MistralClient, api_key: "synthetic-key")

    on_exit(fn ->
      if previous,
        do: Application.put_env(:backfill, Backfill.MistralClient, previous),
        else: Application.delete_env(:backfill, Backfill.MistralClient)
    end)

    tenant = TenantsFixtures.tenant_fixture()
    {user, _tenant, tenant_user} = AccountsFixtures.user_with_tenant_fixture(%{tenant: tenant})
    %{tenant: tenant, actor: Actor.new(user, tenant, tenant_user)}
  end

  defp attrs(ref \\ @ref) do
    %{
      filename: "facture.pdf",
      content_type: "application/pdf",
      content: "%PDF-1.4\nFacture\n",
      external_reference: ref,
      document_type_hint: "invoice",
      source: %{"origin" => "jarvis", "subject" => "Votre facture"}
    }
  end

  test "stores the blob, records the external reference and enqueues extraction", context do
    assert {:created, %Upload{} = upload} =
             Deposit.deposit(context.tenant, attrs(), context.actor)

    assert upload.meta["external_reference"] == @ref
    assert upload.meta["upload_type"] == "document_extraction"
    assert upload.meta["source"] == %{"origin" => "jarvis", "subject" => "Votre facture"}
    assert upload.status == :uploaded

    assert_enqueued(
      worker: DocumentExtractionWorker,
      args: %{
        "upload_id" => upload.id,
        "tenant_id" => context.tenant.id,
        "document_type_hint" => "invoice"
      }
    )
  end

  test "same external reference returns the existing upload", context do
    assert {:created, first} = Deposit.deposit(context.tenant, attrs(), context.actor)
    assert {:existing, second} = Deposit.deposit(context.tenant, attrs(), context.actor)

    assert first.id == second.id
    assert length(all_enqueued(worker: DocumentExtractionWorker)) == 1
    assert Deposit.get_by_external_reference(context.tenant, @ref).id == first.id
  end

  test "concurrent deposits with the same reference create one upload", context do
    results =
      1..2
      |> Enum.map(fn _ ->
        Task.async(fn -> Deposit.deposit(context.tenant, attrs(), context.actor) end)
      end)
      |> Enum.map(&Task.await(&1, 15_000))

    assert Enum.sort(Enum.map(results, &elem(&1, 0))) == [:created, :existing]
    assert results |> Enum.map(&elem(&1, 1).id) |> Enum.uniq() |> length() == 1
    assert TenantRecords.count(context.tenant.id, Upload) == 1
  end

  test "nothing is stored when extraction is not configured", context do
    Application.put_env(:backfill, Backfill.MistralClient, api_key: " ")

    assert {:error, :extraction_unavailable} =
             Deposit.deposit(context.tenant, attrs(), context.actor)

    assert TenantRecords.count(context.tenant.id, Upload) == 0
    assert all_enqueued(worker: DocumentExtractionWorker) == []
  end

  test "an actor without documents:write cannot deposit", context do
    {viewer, _tenant, viewer_membership} =
      AccountsFixtures.user_with_tenant_fixture(%{tenant: context.tenant, role: :viewer})

    assert {:error, :forbidden} =
             Deposit.deposit(
               context.tenant,
               attrs(),
               Actor.new(viewer, context.tenant, viewer_membership)
             )

    assert TenantRecords.count(context.tenant.id, Upload) == 0
  end

  test "a failed extraction keeps the reference: status failed, no duplicate", context do
    Application.put_env(:backfill, Backfill.MistralClient,
      api_key: "synthetic-key",
      req_options: [plug: {Req.Test, __MODULE__}]
    )

    Req.Test.stub(__MODULE__, &Plug.Conn.send_resp(&1, 400, ""))

    assert {:created, upload} = Deposit.deposit(context.tenant, attrs(), context.actor)

    assert {:error, _reason} =
             DocumentExtractionWorker.perform(%Oban.Job{
               args: %{"tenant_id" => context.tenant.id, "upload_id" => upload.id}
             })

    found = Deposit.get_by_external_reference(context.tenant, @ref)
    assert found.id == upload.id
    assert Status.for_upload(context.tenant, found).status == "failed"
    assert {:existing, %{id: same}} = Deposit.deposit(context.tenant, attrs(), context.actor)
    assert same == upload.id
  end

  test "a deposit left without its file is completed by the next deposit", context do
    {:ok, orphan} =
      Import.create_upload(
        %{
          tenant_id: context.tenant.id,
          filename: "facture.pdf",
          content_type: "application/pdf",
          meta: %{"upload_type" => "document_extraction", "external_reference" => @ref}
        },
        tenant: context.tenant.id,
        authorize?: false
      )

    assert {:existing, upload} = Deposit.deposit(context.tenant, attrs(), context.actor)
    assert upload.id == orphan.id
    assert upload.status == :uploaded
    assert_enqueued(worker: DocumentExtractionWorker, args: %{"upload_id" => orphan.id})
  end

  test "same reference in another tenant is a different document", context do
    other = TenantsFixtures.tenant_fixture()
    {user, _tenant, tenant_user} = AccountsFixtures.user_with_tenant_fixture(%{tenant: other})

    assert {:created, mine} = Deposit.deposit(context.tenant, attrs(), context.actor)

    assert {:created, theirs} =
             Deposit.deposit(other, attrs(), Actor.new(user, other, tenant_user))

    refute mine.id == theirs.id
  end
end
