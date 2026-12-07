# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Policies.PackHelpersDeterminismTest do
  use ExUnit.Case, async: true

  alias Backfill.Policies.Error.ValidationError
  alias Backfill.Policies.PackHelpers

  test "entry_date uses persisted canonical dates and never the wall clock" do
    assert PackHelpers.entry_date(%{document_date: ~D[2026-01-15], recorded_at: nil}) ==
             ~D[2026-01-15]

    assert PackHelpers.entry_date(%{
             document_date: nil,
             recorded_at: ~U[2026-02-16 12:34:56Z]
           }) == ~D[2026-02-16]
  end

  test "entry_date rejects a dateless canonical version" do
    assert_raise ValidationError, "Missing required accounting date", fn ->
      PackHelpers.entry_date(%{id: Ash.UUID.generate(), document_date: nil, recorded_at: nil})
    end
  end
end
