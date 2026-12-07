# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Live.NavVisibilityHookTest do
  use ExUnit.Case, async: true

  alias BackfillWeb.Live.NavVisibilityHook

  test "a hidden sidebar preference does not block existing credit and correction routes" do
    for view <- [BackfillWeb.Canonical.CreditMemoLive, BackfillWeb.Canonical.ApplyCreditLive] do
      socket = %Phoenix.LiveView.Socket{
        view: view,
        assigns: %{selected_tenant: %{nav_visibility: %{"credit_memos" => false}}}
      }

      assert {:cont, ^socket} = NavVisibilityHook.on_mount(:check_visibility, %{}, %{}, socket)
    end
  end
end
