# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.AttachmentTest do
  use Backfill.DataCase, async: false
  use Oban.Testing, repo: Backfill.Repo

  require Ash.Query

  alias Backfill.AccountsFixtures
  alias Backfill.Actor
  alias Backfill.Domains.Document
  alias Backfill.FinanceFixtures

  defp setup_tenant_with_invoice(_context) do
    {_user, tenant, _tu, actor} = AccountsFixtures.admin_fixture()

    invoice =
      FinanceFixtures.create_canonical_invoice!(
        %{
          tenant_id: tenant.id,
          source_system: "test",
          source_id: "inv-#{System.unique_integer()}",
          document_type: "invoice",
          document_number: "INV-001",
          total_amount: Decimal.new("100.00"),
          currency: "USD"
        },
        authorize?: false,
        tenant: tenant.id
      )

    %{tenant: tenant, actor: actor, invoice: invoice}
  end

  defp create_attachment!(tenant, invoice, actor, attrs \\ %{}) do
    defaults = %{
      tenant_id: tenant.id,
      record_type: "invoice",
      record_id: invoice.id,
      filename: "test-#{System.unique_integer()}.pdf",
      content_type: "application/pdf",
      byte_size: 1024,
      storage_path:
        "attachments/#{tenant.id}/invoice/#{invoice.id}/#{Ash.UUID.generate()}/test.pdf"
    }

    Document.create_attachment!(Map.merge(defaults, attrs), actor: actor, tenant: tenant.id)
  end

  describe "create" do
    setup :setup_tenant_with_invoice

    test "creates attachment with valid actor and owning record", ctx do
      attachment = create_attachment!(ctx.tenant, ctx.invoice, ctx.actor)

      assert attachment.record_type == "invoice"
      assert attachment.record_id == ctx.invoice.id
      assert attachment.kind == "attachment"
      assert attachment.filename =~ "test-"
    end

    test "sets uploaded_by from actor context, not caller input", ctx do
      attachment = create_attachment!(ctx.tenant, ctx.invoice, ctx.actor)

      assert attachment.uploaded_by == Actor.tenant_user_id(ctx.actor)
    end

    test "uploaded_by is not accepted as input (cannot be spoofed)", ctx do
      # uploaded_by is not in the accept list — passing it raises an error
      assert_raise Ash.Error.Invalid, ~r/No such input.*uploaded_by/, fn ->
        Document.create_attachment!(
          %{
            tenant_id: ctx.tenant.id,
            record_type: "invoice",
            record_id: ctx.invoice.id,
            filename: "test.pdf",
            storage_path: "attachments/#{ctx.tenant.id}/invoice/#{ctx.invoice.id}/abc/test.pdf",
            uploaded_by: Ash.UUID.generate()
          },
          actor: ctx.actor,
          tenant: ctx.tenant.id
        )
      end
    end

    test "system admin can create attachments", ctx do
      system_actor = Actor.system()

      attachment = create_attachment!(ctx.tenant, ctx.invoice, system_actor)

      assert attachment.record_id == ctx.invoice.id
      # System actor has no tenant_user, so uploaded_by is nil
      assert attachment.uploaded_by == nil
    end

    test "member with finance:write can create attachments", ctx do
      {member_user, member_tu} =
        AccountsFixtures.add_user_to_tenant(ctx.tenant, role: :member, email: "member@test.com")

      member_actor = Actor.new(member_user, ctx.tenant, member_tu)

      attachment = create_attachment!(ctx.tenant, ctx.invoice, member_actor)

      assert attachment.record_id == ctx.invoice.id
      assert attachment.uploaded_by == member_tu.id
    end

    test "rejects create for non-existent owning record", ctx do
      fake_id = Ash.UUID.generate()

      assert_raise Ash.Error.Invalid, fn ->
        Document.create_attachment!(
          %{
            tenant_id: ctx.tenant.id,
            record_type: "invoice",
            record_id: fake_id,
            filename: "test.pdf",
            storage_path: "attachments/#{ctx.tenant.id}/invoice/#{fake_id}/abc/test.pdf"
          },
          actor: ctx.actor,
          tenant: ctx.tenant.id
        )
      end
    end

    test "rejects create with invalid record_type", ctx do
      # ArgumentError gets wrapped in Ash.Error.Unknown
      assert_raise Ash.Error.Unknown, ~r/unknown record type/, fn ->
        Document.create_attachment!(
          %{
            tenant_id: ctx.tenant.id,
            record_type: "nonexistent",
            record_id: ctx.invoice.id,
            filename: "test.pdf",
            storage_path: "attachments/test/test.pdf"
          },
          actor: ctx.actor,
          tenant: ctx.tenant.id
        )
      end
    end

    test "rejects create without tenant context", ctx do
      assert_raise Ash.Error.Invalid, ~r/require a tenant to be specified/, fn ->
        Document.create_attachment!(
          %{
            tenant_id: ctx.tenant.id,
            record_type: "invoice",
            record_id: ctx.invoice.id,
            filename: "test.pdf",
            storage_path: "attachments/#{ctx.tenant.id}/invoice/#{ctx.invoice.id}/abc/test.pdf"
          },
          actor: ctx.actor
        )
      end
    end

    test "pins tenant_id to the owner tenant even if caller input differs", ctx do
      fake_tenant_id = Ash.UUID.generate()

      attachment =
        Document.create_attachment!(
          %{
            tenant_id: fake_tenant_id,
            record_type: "invoice",
            record_id: ctx.invoice.id,
            filename: "test.pdf",
            storage_path: "attachments/#{fake_tenant_id}/invoice/#{ctx.invoice.id}/abc/test.pdf"
          },
          actor: ctx.actor,
          tenant: ctx.tenant.id
        )

      assert attachment.tenant_id == ctx.tenant.id
    end

    test "rejects create when tenant context points at a different tenant", ctx do
      {_user2, tenant2, _tu2, _actor2} = AccountsFixtures.admin_fixture()

      assert_raise Ash.Error.Invalid, ~r/cannot access owning invoice record/, fn ->
        Document.create_attachment!(
          %{
            tenant_id: ctx.tenant.id,
            record_type: "invoice",
            record_id: ctx.invoice.id,
            filename: "test.pdf",
            storage_path: "attachments/#{ctx.tenant.id}/invoice/#{ctx.invoice.id}/abc/test.pdf"
          },
          actor: ctx.actor,
          tenant: tenant2.id
        )
      end
    end

    test "supports kind: receipt for expense attachments", ctx do
      expense =
        FinanceFixtures.create_expense!(
          %{
            tenant_id: ctx.tenant.id,
            source_system: "test",
            source_id: "exp-#{System.unique_integer()}",
            document_type: "expense",
            amount: Decimal.new("50.00"),
            currency: "USD",
            expense_date: Date.utc_today()
          },
          authorize?: false,
          tenant: ctx.tenant.id
        )

      attachment =
        Document.create_attachment!(
          %{
            tenant_id: ctx.tenant.id,
            record_type: "expense",
            record_id: expense.id,
            kind: "receipt",
            filename: "receipt.jpg",
            content_type: "image/jpeg",
            byte_size: 2048,
            storage_path:
              "attachments/#{ctx.tenant.id}/expense/#{expense.id}/#{Ash.UUID.generate()}/receipt.jpg"
          },
          actor: ctx.actor,
          tenant: ctx.tenant.id
        )

      assert attachment.kind == "receipt"
    end
  end

  describe "get_by_id" do
    setup :setup_tenant_with_invoice

    test "returns attachment when actor can read owning record", ctx do
      attachment = create_attachment!(ctx.tenant, ctx.invoice, ctx.actor)

      result = Document.get_attachment!(attachment.id, actor: ctx.actor, tenant: ctx.tenant.id)

      assert result.id == attachment.id
    end

    test "system admin can get any attachment", ctx do
      attachment = create_attachment!(ctx.tenant, ctx.invoice, ctx.actor)

      result =
        Document.get_attachment!(attachment.id, actor: Actor.system(), tenant: ctx.tenant.id)

      assert result.id == attachment.id
    end

    test "cross-tenant actor cannot get attachment", ctx do
      attachment = create_attachment!(ctx.tenant, ctx.invoice, ctx.actor)

      # Create a different tenant's actor
      {_user2, _tenant2, _tu2, other_actor} = AccountsFixtures.admin_fixture()

      # Should not find the attachment (different tenant)
      assert_raise Ash.Error.Invalid, fn ->
        Document.get_attachment!(attachment.id, actor: other_actor, tenant: ctx.tenant.id)
      end
    end
  end

  describe "list_for_record" do
    setup :setup_tenant_with_invoice

    test "returns all attachments for a record", ctx do
      a1 = create_attachment!(ctx.tenant, ctx.invoice, ctx.actor)
      a2 = create_attachment!(ctx.tenant, ctx.invoice, ctx.actor)

      results =
        Document.list_attachments_for_record!("invoice", ctx.invoice.id,
          actor: ctx.actor,
          tenant: ctx.tenant.id
        )

      ids = MapSet.new(results, & &1.id)
      assert MapSet.member?(ids, a1.id)
      assert MapSet.member?(ids, a2.id)
    end

    test "returns empty when actor cannot read owning record", ctx do
      _attachment = create_attachment!(ctx.tenant, ctx.invoice, ctx.actor)

      # Create another tenant's actor
      {_user2, _tenant2, _tu2, other_actor} = AccountsFixtures.admin_fixture()

      results =
        Document.list_attachments_for_record!("invoice", ctx.invoice.id,
          actor: other_actor,
          tenant: ctx.tenant.id
        )

      assert results == []
    end

    test "system admin can list attachments for any record", ctx do
      attachment = create_attachment!(ctx.tenant, ctx.invoice, ctx.actor)

      results =
        Document.list_attachments_for_record!("invoice", ctx.invoice.id,
          actor: Actor.system(),
          tenant: ctx.tenant.id
        )

      assert length(results) == 1
      assert hd(results).id == attachment.id
    end
  end

  describe "destroy" do
    setup :setup_tenant_with_invoice

    test "destroys attachment when actor has write access", ctx do
      attachment = create_attachment!(ctx.tenant, ctx.invoice, ctx.actor)

      assert :ok =
               Document.destroy_attachment(attachment, actor: ctx.actor, tenant: ctx.tenant.id)

      # Verify it's gone
      results =
        Document.list_attachments_for_record!("invoice", ctx.invoice.id,
          actor: ctx.actor,
          tenant: ctx.tenant.id
        )

      assert results == []
    end

    test "system admin can destroy attachments", ctx do
      attachment = create_attachment!(ctx.tenant, ctx.invoice, ctx.actor)

      assert :ok =
               Document.destroy_attachment(attachment,
                 actor: Actor.system(),
                 tenant: ctx.tenant.id
               )
    end

    test "enqueues storage cleanup job on destroy", ctx do
      attachment = create_attachment!(ctx.tenant, ctx.invoice, ctx.actor)
      storage_path = attachment.storage_path

      Document.destroy_attachment(attachment, actor: ctx.actor, tenant: ctx.tenant.id)

      assert_enqueued(
        worker: Backfill.Workers.AttachmentCleanupWorker,
        args: %{storage_path: storage_path}
      )
    end
  end

  describe "no broad read" do
    setup :setup_tenant_with_invoice

    test "no primary read action — Ash.read!/2 raises", ctx do
      _attachment = create_attachment!(ctx.tenant, ctx.invoice, ctx.actor)

      # :read action does not exist — only scoped reads (get_by_id, list_for_record)
      # and the internal read_for_relationship are available
      assert_raise ArgumentError, ~r/No such read action/, fn ->
        Backfill.Resources.Attachment
        |> Ash.Query.for_read(:read, %{}, actor: ctx.actor, tenant: ctx.tenant.id)
        |> Ash.read!()
      end
    end

    test "read_for_relationship rejects direct calls", ctx do
      _attachment = create_attachment!(ctx.tenant, ctx.invoice, ctx.actor)

      assert_raise Ash.Error.Invalid, ~r/only available during relationship loads/, fn ->
        Backfill.Resources.Attachment
        |> Ash.Query.for_read(:read_for_relationship, %{},
          actor: ctx.actor,
          tenant: ctx.tenant.id
        )
        |> Ash.read!()
      end
    end
  end

  describe "ResourceAttachment relationship" do
    setup :setup_tenant_with_invoice

    test "invoice can load :attachments relationship", ctx do
      _attachment = create_attachment!(ctx.tenant, ctx.invoice, ctx.actor)

      invoice =
        Backfill.Resources.Finance.Invoice
        |> Ash.Query.for_read(:read, %{}, actor: ctx.actor, tenant: ctx.tenant.id)
        |> Ash.Query.filter(id == ^ctx.invoice.id)
        |> Ash.Query.load(:attachments)
        |> Ash.read_one!()

      assert length(invoice.attachments) == 1
      assert hd(invoice.attachments).record_type == "invoice"
    end
  end
end
