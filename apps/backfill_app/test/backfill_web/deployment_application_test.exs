# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.DeploymentApplicationTest do
  use ExUnit.Case, async: true

  test "the standard application always supervises the Phoenix endpoint" do
    assert BackfillWeb.Endpoint in BackfillWeb.Application.child_specs()
  end
end
