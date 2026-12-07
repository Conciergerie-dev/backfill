# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Testing.Environment do
  @moduledoc """
  Prevents test-company tooling from mutating a production deployment.

  Only local development and test environments may use this tooling.
  """

  @spec ensure_allowed!() :: :ok
  def ensure_allowed! do
    if allowed?() do
      :ok
    else
      raise "test-company tooling is disabled outside dev or test environments"
    end
  end

  @spec allowed?() :: boolean()
  def allowed? do
    Application.get_env(:backfill_core, :environment) in [:dev, :test]
  end
end
