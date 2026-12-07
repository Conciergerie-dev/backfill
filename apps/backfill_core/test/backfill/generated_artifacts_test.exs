# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.GeneratedArtifactsTest do
  use ExUnit.Case, async: true

  alias Backfill.GeneratedArtifacts

  test "checked-in generated artifacts are in sync" do
    assert GeneratedArtifacts.drifted_files() == []
  end
end
