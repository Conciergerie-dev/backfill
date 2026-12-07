# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.TimezonesTest do
  use ExUnit.Case, async: true

  alias Backfill.Timezones

  test "shifts UTC datetimes into tenant-local time during DST" do
    assert {:ok, local} = Timezones.shift_utc(~U[2026-07-06 14:30:00Z], "America/Los_Angeles")

    assert DateTime.to_date(local) == ~D[2026-07-06]
    assert local.hour == 7
    assert local.zone_abbr == "PDT"
  end

  test "converts local midnights around US DST boundaries" do
    assert {:ok, spring_start} =
             Timezones.local_midnight_to_utc(~D[2026-03-08], "America/Los_Angeles")

    assert {:ok, spring_after} =
             Timezones.local_midnight_to_utc(~D[2026-03-09], "America/Los_Angeles")

    assert {:ok, fall_start} =
             Timezones.local_midnight_to_utc(~D[2026-11-01], "America/Los_Angeles")

    assert {:ok, fall_after} =
             Timezones.local_midnight_to_utc(~D[2026-11-02], "America/Los_Angeles")

    assert spring_start == ~U[2026-03-08 08:00:00Z]
    assert spring_after == ~U[2026-03-09 07:00:00Z]
    assert fall_start == ~U[2026-11-01 07:00:00Z]
    assert fall_after == ~U[2026-11-02 08:00:00Z]
  end
end
