# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.RecurringTemplates.ScheduleTest do
  use ExUnit.Case, async: true

  alias Backfill.RecurringTemplates.Schedule

  test "calculates initial and catch-up occurrences through one UTC contract" do
    from = ~U[2026-07-25 00:00:00Z]

    assert Schedule.next_run("* * * * *", from) == ~U[2026-07-25 00:00:00Z]

    assert Schedule.next_future_run("* * * * *", from, ~U[2026-07-25 00:03:30Z]) ==
             ~U[2026-07-25 00:04:00Z]

    assert Schedule.next_run("not a cron", from) == nil
  end
end
