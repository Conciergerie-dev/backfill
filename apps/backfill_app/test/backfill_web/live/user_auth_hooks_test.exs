# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Live.UserAuthHooksTest do
  @moduledoc """
  Tests for native authentication LiveView hooks.

  These tests verify that the auth hooks properly assign session data
  to the socket, particularly the user_token for TOTP flows.
  """
  use BackfillWeb.ConnCase, async: false

  alias Backfill.AccountsFixtures
  alias BackfillWeb.Live.UserAuthHooks

  defp build_socket do
    %Phoenix.LiveView.Socket{
      assigns: %{__changed__: %{}, flash: %{}},
      private: %{live_temp: %{}, lifecycle: %Phoenix.LiveView.Lifecycle{}}
    }
  end

  describe "on_mount/4 :require_auth with test mode" do
    test "assigns nil user_token in test mode" do
      {user, tenant, tenant_user} = AccountsFixtures.user_with_tenant_fixture()

      # Test mode uses current_user_id and current_tenant_id in session
      session = %{
        "current_user_id" => user.id,
        "current_tenant_id" => tenant.id
      }

      socket = build_socket()

      assert {:cont, socket} = UserAuthHooks.on_mount(:require_auth, %{}, session, socket)

      # In test mode, user_token should be nil
      assert socket.assigns.user_token == nil
      assert socket.assigns.current_user.id == user.id
      assert socket.assigns.current_tenant.id == tenant.id
      assert socket.assigns.current_tenant_user.id == tenant_user.id
    end

    test "redirects when no session exists" do
      session = %{}
      socket = build_socket()

      assert {:halt, socket} = UserAuthHooks.on_mount(:require_auth, %{}, session, socket)
      assert match?({:redirect, %{to: "/log-in"}}, socket.redirected)
    end

    test "adds safe return_to path to login redirect" do
      session = %{"return_to" => "/invoices?status=open"}
      socket = build_socket()

      assert {:halt, socket} = UserAuthHooks.on_mount(:require_auth, %{}, session, socket)

      assert match?(
               {:redirect, %{to: "/log-in?return_to=%2Finvoices%3Fstatus%3Dopen"}},
               socket.redirected
             )
    end
  end

  describe "on_mount/4 :mount_user with test mode" do
    test "assigns nil user_token in test mode" do
      {user, tenant, tenant_user} = AccountsFixtures.user_with_tenant_fixture()

      session = %{
        "current_user_id" => user.id,
        "current_tenant_id" => tenant.id
      }

      socket = build_socket()

      assert {:cont, socket} = UserAuthHooks.on_mount(:mount_user, %{}, session, socket)

      assert socket.assigns.user_token == nil
      assert socket.assigns.current_user.id == user.id
      assert socket.assigns.current_tenant.id == tenant.id
      assert socket.assigns.current_tenant_user.id == tenant_user.id
    end

    test "assigns nil values when no session exists" do
      session = %{}
      socket = build_socket()

      assert {:cont, socket} = UserAuthHooks.on_mount(:mount_user, %{}, session, socket)
      assert socket.assigns.user_token == nil
      assert socket.assigns.current_user == nil
      assert socket.assigns.current_tenant == nil
      assert socket.assigns.current_tenant_user == nil
    end
  end

  describe "on_mount/4 :redirect_if_authenticated with test mode" do
    test "redirects when user is authenticated" do
      {user, tenant, _tenant_user} = AccountsFixtures.user_with_tenant_fixture()

      session = %{
        "current_user_id" => user.id,
        "current_tenant_id" => tenant.id
      }

      socket = build_socket()

      assert {:halt, socket} =
               UserAuthHooks.on_mount(:redirect_if_authenticated, %{}, session, socket)

      assert match?({:redirect, %{to: "/dashboard"}}, socket.redirected)
    end

    test "continues when user is not authenticated" do
      session = %{}
      socket = build_socket()

      assert {:cont, _socket} =
               UserAuthHooks.on_mount(:redirect_if_authenticated, %{}, session, socket)
    end
  end
end
