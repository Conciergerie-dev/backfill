# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Accounts.OperatorAccessTest do
  use Backfill.DataCase, async: false

  import Backfill.AccountsFixtures

  alias Backfill.Accounts.{Authentication, OperatorAccess, User, UserToken}
  alias Backfill.Domains.Platform
  alias Backfill.MailDelivery.DisabledAdapter
  alias Ecto.Adapters.SQL.Sandbox

  @password "operator-chosen long password"

  defp credentials do
    %{password: @password, password_confirmation: @password}
  end

  test "first setup creates a usable owner and refuses repeated setup without changing books" do
    attrs = Map.merge(credentials(), %{email: unique_user_email(), company_name: "Local Books"})

    with_rls_role(fn ->
      assert {:ok, %{user: user, tenant: tenant, tenant_user: membership}} =
               OperatorAccess.bootstrap(attrs)

      assert user.is_system_admin
      assert membership.role == :admin
      assert membership.user_id == user.id
      assert {:ok, authenticated} = Authentication.authenticate_password(user.email, @password)
      assert authenticated.id == user.id

      assert {:ok, _, %{id: tenant_id}, %{id: membership_id}} =
               Authentication.session_context(user, nil)

      assert tenant_id == tenant.id
      assert membership_id == membership.id

      assert {:error, :instance_already_initialized} = OperatorAccess.bootstrap(attrs)
      assert Repo.get!(User, user.id).hashed_password == user.hashed_password
    end)
  end

  test "concurrent local setup commits only one owner" do
    emails = [unique_user_email(), unique_user_email()]

    on_exit(fn ->
      Sandbox.unboxed_run(Repo, fn ->
        for email <- emails do
          case Backfill.Accounts.get_user_by_email(email) do
            %User{} = user ->
              tenant = Backfill.Tenants.get_tenant!(user.default_tenant_id)
              {:ok, _} = Backfill.Tenants.delete_tenant(tenant)
              Repo.delete!(user)

            nil ->
              :ok
          end
        end
      end)
    end)

    tasks =
      Enum.map(emails, fn email ->
        Task.async(fn ->
          Sandbox.unboxed_run(Repo, fn ->
            OperatorAccess.bootstrap(
              Map.merge(credentials(), %{
                email: email,
                company_name: "Concurrent setup"
              })
            )
          end)
        end)
      end)

    results = Task.await_many(tasks, 15_000)
    assert Enum.count(results, &match?({:ok, _}, &1)) == 1
    assert Enum.count(results, &(&1 == {:error, :instance_already_initialized})) == 1
  end

  test "invalid setup rolls back the owner and company together" do
    attrs = Map.merge(credentials(), %{email: unique_user_email(), company_name: ""})
    assert {:error, _} = OperatorAccess.bootstrap(attrs)
    refute Backfill.Accounts.get_user_by_email(attrs.email)
    assert {:ok, _} = OperatorAccess.bootstrap(%{attrs | company_name: "Valid Company"})
  end

  test "existing company without users also blocks setup under RLS" do
    tenant_id = Ecto.UUID.generate()

    Platform.create_tenant!(%{id: tenant_id, name: "Existing", slug: tenant_id},
      tenant: tenant_id,
      authorize?: false
    )

    with_rls_role(fn ->
      assert {:error, :instance_already_initialized} =
               OperatorAccess.bootstrap(
                 Map.merge(credentials(), %{
                   email: unique_user_email(),
                   company_name: "Must not create"
                 })
               )
    end)
  end

  test "local recovery preserves identity, membership and TOTP and revokes every token" do
    {user, tenant, membership} = user_with_tenant_fixture()

    user =
      Repo.update!(
        Ecto.Changeset.change(user,
          totp_enabled: true,
          totp_secret: "existing-totp-secret",
          totp_last_counter: 42
        )
      )

    token = Authentication.generate_session_token(user)
    Authentication.deliver_password_reset(user.email, & &1)
    Phoenix.PubSub.subscribe(Backfill.PubSub, "user:#{user.id}")

    assert {:ok, updated} = OperatorAccess.recover(user.email, credentials())
    assert updated.id == user.id
    assert updated.totp_enabled
    assert updated.totp_secret == user.totp_secret
    assert updated.totp_last_counter == 42
    assert {:ok, _, _, recovered_membership} = Authentication.session_context(updated, tenant.id)
    assert recovered_membership.id == membership.id
    assert recovered_membership.role == membership.role
    refute Authentication.get_user_by_session_token(token)
    assert Repo.aggregate(UserToken, :count) == 0
    assert_receive {:force_logout, id}
    assert id == user.id
    assert {:ok, _} = Authentication.authenticate_password(user.email, @password)

    assert {:ok, recovered} = OperatorAccess.recover(user.email, credentials(), reset_totp?: true)
    refute recovered.totp_enabled
    assert is_nil(recovered.totp_secret)
    assert is_nil(recovered.totp_last_counter)
  end

  test "invalid recovery leaves credentials, sessions and TOTP untouched" do
    user = user_fixture()
    token = Authentication.generate_session_token(user)

    assert {:error, %Ecto.Changeset{}} =
             OperatorAccess.recover(
               user.email,
               %{
                 password: "short",
                 password_confirmation: "short"
               },
               reset_totp?: true
             )

    assert Authentication.get_user_by_session_token(token)

    assert {:error, :active_user_not_found} =
             OperatorAccess.recover("unknown@example.com", credentials())

    Repo.update!(Ecto.Changeset.change(user, deactivated_at: DateTime.utc_now()))
    assert {:error, :active_user_not_found} = OperatorAccess.recover(user.email, credentials())
  end

  test "disabled mail returns an actionable error without delivery" do
    previous = Application.fetch_env!(:backfill_core, Backfill.Mailer)

    Application.put_env(:backfill_core, Backfill.Mailer, adapter: DisabledAdapter)

    on_exit(fn -> Application.put_env(:backfill_core, Backfill.Mailer, previous) end)

    email =
      Swoosh.Email.new()
      |> Swoosh.Email.from("sender@example.com")
      |> Swoosh.Email.to("recipient@example.com")
      |> Swoosh.Email.subject("Optional delivery")
      |> Swoosh.Email.text_body("Synthetic test")

    assert {:error, :mail_not_configured} = Backfill.MailDelivery.deliver(email)
  end
end
