# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Platform.CapabilityBrokerTest do
  use ExUnit.Case, async: true

  alias Backfill.Platform.CapabilityBroker
  alias Backfill.Platform.CapabilityBroker.DeniedError

  test "allows every known capability in the standard application" do
    assert Enum.all?(CapabilityBroker.capabilities(), &CapabilityBroker.allowed?/1)
    assert CapabilityBroker.granted_capabilities!() == CapabilityBroker.capabilities()
  end

  test "unknown capabilities are denied" do
    assert {:error, %DeniedError{reason: "unknown capability"}} =
             CapabilityBroker.authorize(:arbitrary_network)
  end

  test "authorization denials emit telemetry" do
    handler_id = {__MODULE__, self()}
    test_pid = self()

    :telemetry.attach(
      handler_id,
      [:backfill, :capability, :denied],
      fn event, measurements, metadata, _config ->
        send(test_pid, {:telemetry, event, measurements, metadata})
      end,
      nil
    )

    on_exit(fn -> :telemetry.detach(handler_id) end)

    assert {:error, %DeniedError{}} = CapabilityBroker.authorize(:arbitrary_network)

    assert_receive {:telemetry, [:backfill, :capability, :denied], %{count: 1}, metadata}
    assert metadata.capability == :arbitrary_network
    assert metadata.reason == "unknown capability"
  end
end
