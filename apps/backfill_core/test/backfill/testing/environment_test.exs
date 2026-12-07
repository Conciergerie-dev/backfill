# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Testing.EnvironmentTest do
  use ExUnit.Case, async: false

  alias Backfill.Testing.Environment

  test "preview environment variables cannot enable destructive tooling in production" do
    original_environment = Application.get_env(:backfill_core, :environment)
    original_preview_mode = System.get_env("PREVIEW_MODE")

    on_exit(fn ->
      Application.put_env(:backfill_core, :environment, original_environment)

      if original_preview_mode,
        do: System.put_env("PREVIEW_MODE", original_preview_mode),
        else: System.delete_env("PREVIEW_MODE")
    end)

    Application.put_env(:backfill_core, :environment, :prod)
    System.put_env("PREVIEW_MODE", "true")

    refute Environment.allowed?()
    assert_raise RuntimeError, ~r/disabled outside dev/, &Environment.ensure_allowed!/0
  end
end
