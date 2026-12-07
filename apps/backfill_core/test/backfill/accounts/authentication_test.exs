# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Accounts.AuthenticationTest do
  use Backfill.DataCase, async: true
  import Backfill.AccountsFixtures
  import Swoosh.TestAssertions
  alias Backfill.Accounts.{Authentication, User, UserToken}

  @password "a sufficiently long password"

  test "passwords are hashed, confirmed accounts authenticate, and invalid credentials fail" do
    user = user_fixture()

    updated =
      user
      |> User.password_changeset(%{password: @password, password_confirmation: @password})
      |> Repo.update!()

    refute updated.hashed_password == @password
    assert {:ok, %{id: id}} = Authentication.authenticate_password(user.email, @password)
    assert id == user.id

    assert {:error, :invalid_credentials} =
             Authentication.authenticate_password(user.email, "incorrect")

    assert {:error, :invalid_credentials} =
             Authentication.authenticate_password("missing@example.com", @password)

    assert {:error, :invalid_credentials} =
             Authentication.authenticate_password(user.email, String.duplicate("a", 73))

    Repo.update!(Ecto.Changeset.change(user, deactivated_at: DateTime.utc_now()))

    assert {:error, :invalid_credentials} =
             Authentication.authenticate_password(user.email, @password)
  end

  test "password validation rejects short, mismatching, and overlong UTF-8 passwords" do
    user = user_fixture()

    refute User.password_changeset(user, %{password: "short", password_confirmation: "short"}).valid?

    refute User.password_changeset(user, %{
             password: @password,
             password_confirmation: "different"
           }).valid?

    refute User.password_changeset(user, %{
             password: String.duplicate("é", 37),
             password_confirmation: String.duplicate("é", 37)
           }).valid?
  end

  test "session tokens are hashed, expire, and revoke independently" do
    user = user_fixture()
    token = Authentication.generate_session_token(user)
    second = Authentication.generate_session_token(user)

    stored =
      Repo.one!(
        from(t in UserToken,
          where: t.token == ^:crypto.hash(:sha256, Base.url_decode64!(token, padding: false))
        )
      )

    refute stored.token == token
    assert Authentication.get_user_by_session_token(token).id == user.id
    Authentication.delete_session_token(token)
    refute Authentication.get_user_by_session_token(token)
    assert Authentication.get_user_by_session_token(second)

    Repo.update_all(UserToken,
      set: [inserted_at: DateTime.add(DateTime.utc_now(:second), -31, :day)]
    )

    refute Authentication.get_user_by_session_token(second)
    refute Authentication.get_user_by_session_token("invalid")
  end

  test "password setup preserves existing membership, consumes the token, and invalidates sessions" do
    {user, tenant, membership} = user_with_tenant_fixture()
    assert is_nil(user.hashed_password)
    session = Authentication.generate_session_token(user)
    pid = self()

    assert {:ok, _} =
             Authentication.deliver_password_reset(user.email, fn token ->
               send(pid, {:token, token})
               "https://example.com/reset-password/#{token}"
             end)

    assert_receive {:token, token}
    assert_email_sent(subject: "Set your Backfill password")

    assert {:ok, updated} =
             Authentication.reset_password(token, %{
               password: @password,
               password_confirmation: @password
             })

    assert updated.id == user.id

    assert {:ok, _, selected_tenant, selected_membership} =
             Authentication.session_context(updated, tenant.id)

    assert selected_tenant.id == tenant.id
    assert selected_membership.id == membership.id
    assert selected_membership.role == membership.role

    assert {:error, :invalid_token} =
             Authentication.reset_password(token, %{
               password: @password,
               password_confirmation: @password
             })

    refute Authentication.get_user_by_session_token(session)
    assert Repo.aggregate(UserToken, :count) == 0
    assert {:ok, _} = Authentication.authenticate_password(user.email, @password)
  end

  test "unknown recovery email creates no account and sends no email" do
    assert :ok = Authentication.deliver_password_reset("unknown@example.com", & &1)
    refute Backfill.Accounts.get_user_by_email("unknown@example.com")
    refute_email_sent()
  end

  test "tenant selection cannot cross into another user's company" do
    {user, tenant, _} = user_with_tenant_fixture()
    {_, other_tenant, _} = user_with_tenant_fixture()
    assert {:ok, _, selected, _} = Authentication.session_context(user, other_tenant.id)
    assert selected.id == tenant.id
  end

  test "pending invite is accepted only after mailbox verification" do
    {_, tenant, _} = user_with_tenant_fixture()
    email = "invited@example.com"

    {:ok, invite} =
      Backfill.Resources.TenantUser
      |> Ash.Changeset.for_create(
        :create_invite,
        %{tenant_id: tenant.id, invited_email: email, role: :viewer},
        tenant: tenant.id,
        authorize?: false
      )
      |> Ash.create()

    pid = self()

    assert {:ok, _} =
             Authentication.deliver_password_reset(email, fn token ->
               send(pid, {:token, token})
               "https://example.com/#{token}"
             end)

    assert_receive {:token, token}
    user = Backfill.Accounts.get_user_by_email(email)
    assert :error = Authentication.session_context(user, tenant.id)

    assert {:ok, verified} =
             Authentication.reset_password(token, %{
               password: @password,
               password_confirmation: @password
             })

    assert {:ok, _, _, membership} = Authentication.session_context(verified, tenant.id)
    assert membership.id == invite.id
    assert membership.role == :viewer
  end

  test "expired recovery token and token for a changed email cannot reset a password" do
    user = user_fixture()
    pid = self()

    Authentication.deliver_password_reset(user.email, fn token ->
      send(pid, {:token, token})
      token
    end)

    assert_receive {:token, token}

    Repo.update_all(UserToken,
      set: [inserted_at: DateTime.add(DateTime.utc_now(:second), -31, :minute)]
    )

    assert {:error, :invalid_token} =
             Authentication.reset_password(token, %{
               password: @password,
               password_confirmation: @password
             })

    Authentication.deliver_password_reset(user.email, fn token ->
      send(pid, {:token, token})
      token
    end)

    assert_receive {:token, next_token}
    user |> Ecto.Changeset.change(email: "changed@example.com") |> Repo.update!()

    assert {:error, :invalid_token} =
             Authentication.reset_password(next_token, %{
               password: @password,
               password_confirmation: @password
             })
  end
end
