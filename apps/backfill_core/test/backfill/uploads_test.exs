# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.UploadsTest do
  use Backfill.DataCase

  alias Backfill.AccountsFixtures
  alias Backfill.Actor
  alias Backfill.Domains.Import
  alias Backfill.Storage
  alias Backfill.Uploads

  setup do
    {_user, tenant, _membership, actor} = AccountsFixtures.member_fixture()
    %{tenant: tenant, actor: actor}
  end

  test "creating an upload requires an explicit actor", ctx do
    for opts <- [[], [actor: nil], [authorize?: false]] do
      assert_raise Ash.Error.Forbidden, fn ->
        Uploads.create_session!(ctx.tenant, %{filename: "receipt.pdf"}, opts)
      end
    end

    assert Import.list_uploads!(nil, nil, %{}, tenant: ctx.tenant.id, authorize?: false) == []
  end

  test "viewer and foreign tenant actors cannot create upload sessions", ctx do
    {_user, _tenant, _membership, viewer} =
      AccountsFixtures.user_with_role_fixture(:viewer, %{tenant: ctx.tenant})

    {_user, _tenant, _membership, foreign} = AccountsFixtures.member_fixture()

    for actor <- [viewer, foreign] do
      assert_raise Ash.Error.Forbidden, fn ->
        Uploads.create_session!(ctx.tenant, %{filename: "receipt.pdf"}, actor: actor)
      end
    end

    assert Import.list_uploads!(nil, nil, %{}, tenant: ctx.tenant.id, authorize?: false) == []
  end

  test "blob authorization runs before storage writes", ctx do
    upload = Uploads.create_session!(ctx.tenant, %{filename: "receipt.pdf"}, actor: ctx.actor)

    {_user, _tenant, _membership, viewer} =
      AccountsFixtures.user_with_role_fixture(:viewer, %{tenant: ctx.tenant})

    {_user, foreign_tenant, _membership, foreign} = AccountsFixtures.member_fixture()
    key = "uploads/#{ctx.tenant.id}/#{upload.id}-receipt.pdf"
    foreign_key = "uploads/#{foreign_tenant.id}/#{upload.id}-receipt.pdf"

    for {tenant, actor} <- [{ctx.tenant, nil}, {ctx.tenant, viewer}, {foreign_tenant, foreign}] do
      assert_raise Ash.Error.Forbidden, fn ->
        Uploads.store_blob!(tenant, upload, "must not be stored", actor: actor)
      end
    end

    assert {:error, _} = Storage.get_upload(key)
    assert {:error, _} = Storage.get_upload(foreign_key)

    assert Import.get_upload!(upload.id, tenant: ctx.tenant.id, authorize?: false).status ==
             :pending
  end

  test "an authorized member can create and store an upload", ctx do
    upload = Uploads.create_session!(ctx.tenant, %{filename: "receipt.pdf"}, actor: ctx.actor)
    stored = Uploads.store_blob!(ctx.tenant, upload, "PDF fixture", actor: ctx.actor)
    on_exit(fn -> Storage.delete_attachment(stored.storage_path) end)

    assert stored.status == :uploaded
    assert stored.byte_size == byte_size("PDF fixture")
    assert {:ok, "PDF fixture"} = Storage.get_upload(stored.storage_path)
  end

  test "trusted background callers may explicitly use the system actor", ctx do
    actor = Actor.system()
    upload = Uploads.create_session!(ctx.tenant, %{filename: "receipt.pdf"}, actor: actor)
    stored = Uploads.store_blob!(ctx.tenant, upload, "Background PDF fixture", actor: actor)
    on_exit(fn -> Storage.delete_attachment(stored.storage_path) end)

    assert stored.status == :uploaded
    assert {:ok, "Background PDF fixture"} = Storage.get_upload(stored.storage_path)
  end
end
