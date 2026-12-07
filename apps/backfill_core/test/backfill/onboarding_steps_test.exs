# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.OnboardingStepsTest do
  use ExUnit.Case, async: true

  alias Backfill.Onboarding

  test "bank setup leads directly to completion" do
    assert Onboarding.steps() == [:welcome, :coa, :bank, :complete]
    assert Onboarding.next_step(:bank) == :complete
    assert Onboarding.previous_step(:complete) == :bank
    assert Onboarding.total_steps() == 3
  end

  test "persisted retired agent steps can still complete" do
    assert Onboarding.next_step(:agent) == :complete
  end
end
