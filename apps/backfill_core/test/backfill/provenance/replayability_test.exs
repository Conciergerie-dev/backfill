# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.ReplayabilityTest do
  use ExUnit.Case, async: true

  alias Backfill.Provenance.Replayability

  test "stored Stripe commands still receive codec-specific validation without a live writer" do
    assert {:unsupported, "payout_command_schema_unsupported"} =
             Replayability.classify(1, %{"codec" => "finance.payout", "codec_version" => 1})

    assert {:unsupported, "command_codec_not_registered"} =
             Replayability.classify(99, %{"codec" => "finance.payout", "codec_version" => 99})
  end

  test "fails closed until a document-specific command codec is registered" do
    command = %{
      "lines" => [
        %{"line_key" => "line-1", "account_id" => Ecto.UUID.generate(), "amount" => "10"}
      ]
    }

    assert {:unsupported, "command_codec_not_registered"} = Replayability.classify(1, command)

    assert {:error, message} = Replayability.validate(1, command, :replayable, nil)
    assert message =~ "does not match"

    assert :ok =
             Replayability.validate(1, command, :unsupported, "command_codec_not_registered")
  end
end
