# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Test.QontoStubConnector do
  @moduledoc false
  @behaviour Backfill.Connectors.Contract

  alias Backfill.Connectors.{Descriptor, Error, Stream}

  @impl true
  def descriptor do
    %Descriptor{
      key: "qonto",
      provider: "qonto",
      name: "Qonto stub",
      package: "qonto_stub",
      version: "0.1.0",
      host_requirement: "~> 0.1",
      currency_capabilities: %{
        "currencies" => %{"mode" => "pass_through"},
        "amountUnit" => "major",
        "taxInclusivity" => "not_applicable",
        "settlementCurrency" => "not_available",
        "fxRates" => "not_available",
        "countryRestrictions" => %{"mode" => "provider"}
      },
      http_origins: ["https://thirdparty.qonto.com"],
      canonical_types: ~w(bank_account bank_transaction),
      capabilities: [:poll],
      settings_schema: %{
        "type" => "object",
        "additionalProperties" => false,
        "properties" => %{}
      },
      streams: [
        %Stream{key: "bank_transactions", label: "Bank transactions", default_enabled?: true}
      ]
    }
  end

  @impl true
  def test_connection(_context), do: {:ok, %{"connected" => true}}

  @impl true
  def prepare_stream(_context, _definition),
    do: {:error, %Error{kind: :unsupported, message: "stub"}}

  @impl true
  def fetch_page(_context, _definition, _prepared, _checkpoint),
    do: {:error, %Error{kind: :unsupported, message: "stub"}}

  @impl true
  def normalize(_record, _settings, _context),
    do: {:error, %Error{kind: :unsupported, message: "stub"}}

  def attachments(_context, source_id) do
    Agent.get_and_update(__MODULE__, fn %{calls: calls, responder: responder} = state ->
      {responder.(source_id), %{state | calls: calls ++ [source_id]}}
    end)
  end
end
