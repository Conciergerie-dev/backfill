# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Policies.ConfigTest do
  use ExUnit.Case, async: true

  alias Backfill.Policies.Config

  test "resolves posting mode from persisted JSON policy configuration" do
    tenant = %{posting_mode: :require_approval}

    assert Config.get_posting_mode(%{policy_config: %{"posting_mode" => "auto_post"}}, tenant) ==
             :auto_post

    assert Config.get_posting_mode(%{policy_config: %{posting_mode: :require_approval}}, tenant) ==
             :require_approval
  end
end
