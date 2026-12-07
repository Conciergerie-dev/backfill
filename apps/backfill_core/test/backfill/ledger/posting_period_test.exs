# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Ledger.PostingPeriodTest do
  use ExUnit.Case, async: true

  alias Backfill.Ledger.PostingPeriod

  test "formats dates as zero-padded monthly posting periods" do
    assert PostingPeriod.for_date(~D[2026-01-31]) == "2026-01"
    assert PostingPeriod.for_date(~D[2026-12-01]) == "2026-12"
  end

  test "preserves a missing date" do
    assert PostingPeriod.for_date(nil) == nil
  end
end
